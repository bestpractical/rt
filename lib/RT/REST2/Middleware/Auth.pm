# BEGIN BPS TAGGED BLOCK {{{
#
# COPYRIGHT:
#
# This software is Copyright (c) 1996-2026 Best Practical Solutions, LLC
#                                          <sales@bestpractical.com>
#
# (Except where explicitly superseded by other copyright notices)
#
#
# LICENSE:
#
# This work is made available to you under the terms of Version 2 of
# the GNU General Public License. A copy of that license should have
# been provided with this software, but in any event can be snarfed
# from www.gnu.org.
#
# This work is distributed in the hope that it will be useful, but
# WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
# General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program; if not, write to the Free Software
# Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA
# 02110-1301 or visit their web page on the internet at
# http://www.gnu.org/licenses/old-licenses/gpl-2.0.html.
#
#
# CONTRIBUTION SUBMISSION POLICY:
#
# (The following paragraph is not intended to limit the rights granted
# to you to modify and distribute this software under the terms of
# the GNU General Public License and is only of importance to you if
# you choose to contribute your changes and enhancements to the
# community by submitting them to Best Practical Solutions, LLC.)
#
# By intentionally submitting any modifications, corrections or
# derivatives to this work, or any other work intended for use with
# Request Tracker, to Best Practical Solutions, LLC, you confirm that
# you are the copyright holder for those contributions and you grant
# Best Practical Solutions,  LLC a nonexclusive, worldwide, irrevocable,
# royalty-free, perpetual, license to use, copy, create derivative
# works based on those contributions, and sublicense and distribute
# those contributions and any derivatives thereof.
#
# END BPS TAGGED BLOCK }}}

package RT::REST2::Middleware::Auth;

use strict;
use warnings;

use base 'Plack::Middleware';

use Plack::Response;
use RT::REST2::Util 'error_as_json';
use JSON ();

our @auth_priority = qw(
    login_from_cookie
    login_from_authtoken
    login_from_basicauth
);

our %SAFE_METHODS = map { $_ => 1 } qw(GET HEAD OPTIONS);

sub call {
    my ($self, $env) = @_;

    RT::ConnectToDatabase();
    for my $method (@auth_priority) {
        last if $env->{'rt.current_user'} = $self->$method($env);
    }

    if ($env->{'rt.current_user'}) {
        return $self->app->($env);
    }
    elsif ($env->{'rt.csrf'}) {
        return $self->forbidden($env);
    }
    else {
        return $self->unauthorized($env);
    }
}

sub login_from_cookie {
    my ($self, $env) = @_;

    # allow reusing authentication from the ordinary web UI so that
    # among other things our JS can use REST2
    if ($env->{HTTP_COOKIE}) {
        unless ($self->request_origin_allowed($env)) {
            $env->{'rt.csrf'} = 1;
            return;
        }

        no warnings 'redefine';

        # this is foul but LoadSessionFromCookie doesn't have a hook for
        # saying "look up cookie in my $env". this beats duplicating
        # LoadSessionFromCookie
        local *RT::Interface::Web::RequestENV = sub { return $env->{$_[0]} };

        local *HTML::Mason::Commands::session;
        local $HTML::Mason::Commands::r = HTML::Mason::FakeApache->new;

        RT::Interface::Web::LoadSessionFromCookie();

        if (RT::Interface::Web::_UserLoggedIn) {
            # A force-gated web session can't be used for REST2 either. The env
            # flag makes unauthorized() return 401 instead of its cookie 302.
            if ( RT->Config->Get('ExistingPasswordPolicyAction') eq 'force'
                && $HTML::Mason::Commands::session{ExistingPasswordPolicyViolation} )
            {
                RT->Logger->error("REST/2.0 cookie auth rejected: existing password violates policy");
                $env->{'rt.existing_password_policy_gated'} = 1;
                return;
            }
            return $HTML::Mason::Commands::session{CurrentUser};
        }
        else {
            $env->{err_headers_out} = $HTML::Mason::Commands::r->err_headers_out;
        }
    }

    return;
}

sub login_from_authtoken {
    my ($self, $env) = @_;

    # needs RT::Authen::Token extension
    return unless RT::AuthToken->can('Create');

    # Authorization: token 2-14-7-abcdef header (user 14, token 7)
    my ($authstring) = ($env->{HTTP_AUTHORIZATION}||'') =~ /^token (.*)$/i;

    # or ?token=2-14-7-abcdef query parameter
    $authstring ||= Plack::Request->new($env)->parameters->{token};

    if ($authstring) {
        my ($user_obj, $token) = RT::Authen::Token->UserForAuthString($authstring);
        return $user_obj;
    }

    return;
}

sub login_from_basicauth {
    my ($self, $env) = @_;

    require MIME::Base64;
    if (($env->{HTTP_AUTHORIZATION}||'') =~ /^basic (.*)$/i) {
        my($user, $pass) = split /:/, (MIME::Base64::decode($1) || ":"), 2;
        my $cu = RT::CurrentUser->new;
        $cu->Load($user);

        # Load the RT system user as well to avoid timing side channel
        my $system_user = RT::CurrentUser->new();
        $system_user->Load(1);    # User with ID 1 should always exist!

        if ($cu->id and $cu->IsPassword($pass)) {
            unless ( RT->Config->Get('DisableMFA') ) {
                my $user_su = RT::User->new( RT->SystemUser );
                $user_su->Load( $cu->Id );
                my $mode = $user_su->EffectiveMFAPolicy->{Mode} // 'Off';
                if ( $mode eq 'Required' || ( $mode eq 'Optional' && $user_su->TOTPEnrolled ) ) {
                    RT->Logger->error("REST login rejected for $user: MFA required, use an auth token");
                    return;
                }
            }

            if ( RT->Config->Get('ExistingPasswordPolicyAction') eq 'force' ) {
                my $user_su = RT::User->new( RT->SystemUser );
                $user_su->Load( $cu->Id );
                my ($ok) = $user_su->ValidatePassword($pass);
                unless ($ok) {
                    RT->Logger->error("REST login rejected for $user: existing password violates policy");
                    $env->{'rt.existing_password_policy_gated'} = 1;
                    return;
                }
            }

            return $cu;
        }
        else {
            if (!$cu->id) {
                # Avoid timing side channel... always run IsPassword
                $system_user->IsPassword($pass);
            }
            RT->Logger->info("Failed login for $user");
            return;
        }
    }

    return;
}

sub request_origin_allowed {
    my $self = shift;
    my $env = shift;

    return 1 if $SAFE_METHODS{ $env->{REQUEST_METHOD} || '' };
    return 1 unless RT->Config->Get('RestrictReferrer');

    my $origin = $env->{HTTP_ORIGIN} || $env->{HTTP_REFERER};
    return 0 unless $origin and $origin ne 'null';

    my ($allowed) = RT::Interface::Web::IsRefererCSRFWhitelisted($origin);
    return $allowed ? 1 : 0;
}

sub forbidden {
    my $self = shift;
    my $env = shift;

    RT->Logger->notice(
        "Possible CSRF: REST2 " . ($env->{REQUEST_METHOD} || '') . " request from origin "
        . ($env->{HTTP_ORIGIN} || $env->{HTTP_REFERER} || '(none supplied)')
        . " is not allowed by RT's configured hostname or whitelisted hosts"
    );

    my $body = JSON::to_json( { message => 'Cross-site request forgery protection refused this request' } );
    return [
        403,
        [ 'Content-Type'   => 'application/json; charset=utf-8',
          'Content-Length' => length $body ],
        [ $body ],
    ];
}

sub _looks_like_browser {
    my $self = shift;
    my $env = shift;

    return 1 if $env->{HTTP_COOKIE};
    return 1 if $env->{HTTP_USER_AGENT} =~ /Mozilla/;
    return 0;
}

sub unauthorized {
    my $self = shift;
    my $env = shift;

    # Set for force-gated sessions and password logins
    # JSON so ErrorAsJSON doesn't replace the message with a generic one
    if ($env->{'rt.existing_password_policy_gated'}) {
        my $res = Plack::Response->new(401);
        error_as_json( $res, undef,
            'Your password no longer meets the current password policy. Log in via the web interface to update it.' );
        return $res->finalize;
    }

    if ($self->_looks_like_browser($env)) {
        my $url = RT->Config->Get('WebPath') . '/';
        return [
            302,
            [ 'Location' => $url, %{$env->{err_headers_out} || {}} ],
            [ "Login required" ],
        ];
    }
    else {
        my $body = 'Authorization required';
        return [
            401,
            [ 'Content-Type' => 'text/plain',
              'Content-Length' => length $body ],
            [ $body ],
        ];
    }
}

RT::Base->_ImportOverlays();

1;
