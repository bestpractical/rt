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

## Portions Copyright 2000 Tobias Brox <tobix@fsck.com>

## This is a library of static subs to be used by the Mason web
## interface to RT

=head1 NAME

RT::Interface::Web


=cut

use strict;
use warnings;
use 5.26.3;

package RT::Interface::Web;

use RT::SavedSearches;
use RT::CustomRoles;
use URI qw();
use URI::QueryParam;
use RT::Interface::Web::Menu;
use RT::Interface::Web::Session;
use RT::Interface::Web::Scrubber;
use RT::Interface::Web::Scrubber::Permissive;
use RT::Interface::Web::Scrubber::Restrictive;
use RT::Util ();
use Digest::MD5 ();
use List::MoreUtils qw();
use JSON qw();
use Plack::Util;
use HTTP::Status qw();
use Regexp::Common;
use RT::Shortener;
use RT::Interface::Web::ReportsRegistry;
use MIME::Base64;
use Digest::SHA 'sha1_hex';
use Time::HiRes;

our @SHORTENER_SEARCH_FIELDS
    = qw/Class ObjectType BaseQuery Query Format RowsPerPage Order OrderBy ExtraQueryParams ResultPage/;
our @SHORTENER_CHART_FIELDS = qw/Width Height ChartStyle GroupBy ChartFunction StackedGroupBy ChartOrderBy ChartOrder ChartLimit ChartLimitType/;

# Arguments ExpandShortenerCode can set: the search and chart fields come from
# the shortener content, the rest from the saved search that content names
our @SHORTENER_ARGS = (
    @SHORTENER_SEARCH_FIELDS,
    @SHORTENER_CHART_FIELDS,
    qw/SavedSearchId SavedChartSearchId SavedSearchLoad SearchType SearchFields/,
);

=head2 SquishedCSS $style

=cut

my %SQUISHED_CSS;
sub SquishedCSS {
    my $style = shift or die "need name";
    return $SQUISHED_CSS{$style} if $SQUISHED_CSS{$style};
    require RT::Squish::CSS;
    my $css = RT::Squish::CSS->new( Style => $style );
    $SQUISHED_CSS{ $css->Style } = $css;
    return $css;
}

=head2 SquishedJS

=cut

my $SQUISHED_JS;
sub SquishedJS {
    return $SQUISHED_JS if $SQUISHED_JS;

    require RT::Squish::JS;
    my $js = RT::Squish::JS->new();
    $SQUISHED_JS = $js;
    return $js;
}

=head2 JSFiles

=cut

sub JSFiles {
    return qw{
        jquery-3.6.0.min.js
        jquery_noconflict.js
        init.js
        htmx.min.js
        tom-select.complete.min.js
        popper.min.js
        bootstrap.min.js
        bootstrap-combobox.js
        tempus-dominus.min.js
        i18n.js
        util.js
        autocomplete.js
        history-folding.js
        cascaded.js
        forms.js
        event-registration.js
        mousetrap.min.js
        keyboard-shortcuts.js
        assets.js
        /static/RichText5/ckeditor5.umd.min.js
        dropzone.min.js
        quoteselection.js
        rights-inspector.js
        chart.min.js
        chartjs-plugin-colorschemes.min.js
        jquery.jgrowl.min.js
        pagelayout.js
        }, RT->Config->Get('JSFiles');
}

=head2 ClearSquished

Removes the cached CSS and JS entries, forcing them to be regenerated
on next use.

=cut

sub ClearSquished {
    undef $SQUISHED_JS;
    %SQUISHED_CSS = ();
}

=head2 EscapeHTML SCALARREF

Does a CSS-busting but minimalist escaping of whatever HTML you're passing in.

=cut

sub EscapeHTML {
    my $ref = shift;
    return unless defined $$ref;

    $$ref =~ s/&/&#38;/g;
    $$ref =~ s/</&lt;/g;
    $$ref =~ s/>/&gt;/g;
    $$ref =~ s/\(/&#40;/g;
    $$ref =~ s/\)/&#41;/g;
    $$ref =~ s/"/&#34;/g;
    $$ref =~ s/'/&#39;/g;
}

=head2 EscapeURI SCALARREF

Escapes URI component according to RFC2396

=cut

sub EscapeURI {
    my $ref = shift;
    return unless defined $$ref;

    use bytes;
    $$ref =~ s/([^a-zA-Z0-9_.!~*'()-])/uc sprintf("%%%02X", ord($1))/eg;
}

=head2 EncodeJSON SCALAR

Encodes the SCALAR to JSON and returns a JSON Unicode (B<not> UTF-8) string.
SCALAR may be a simple value or a reference.

=cut

sub EncodeJSON {
    my $s = JSON::to_json(shift, { allow_nonref => 1, @_ });
    $s =~ s{/}{\\/}g;
    return $s;
}

sub _encode_surrogates {
    my $uni = $_[0] - 0x10000;
    return ($uni /  0x400 + 0xD800, $uni % 0x400 + 0xDC00);
}

sub EscapeJS {
    my $ref = shift;
    return unless defined $$ref;

    $$ref = "'" . join('',
                 map {
                     chr($_) =~ /[a-zA-Z0-9]/ ? chr($_) :
                     $_  <= 255   ? sprintf("\\x%02X", $_) :
                     $_  <= 65535 ? sprintf("\\u%04X", $_) :
                     sprintf("\\u%X\\u%X", _encode_surrogates($_))
                 } unpack('U*', $$ref))
        . "'";
}

=head2 WebCanonicalizeInfo();

Different web servers set different environmental variables. This
function must return something suitable for REMOTE_USER. By default,
just downcase REMOTE_USER env

=cut

sub WebCanonicalizeInfo {
    return RequestENV('REMOTE_USER') ? lc RequestENV('REMOTE_USER') : RequestENV('REMOTE_USER');
}



=head2 WebRemoteUserAutocreateInfo($user);

Returns a hash of user attributes, used when WebRemoteUserAutocreate is set.

=cut

sub WebRemoteUserAutocreateInfo {
    my $user = shift;

    my %user_info;

    # default to making Privileged users, even if they specify
    # some other default Attributes
    if ( !$RT::UserAutocreateDefaultsOnLogin
        || ( ref($RT::UserAutocreateDefaultsOnLogin) && not exists $RT::UserAutocreateDefaultsOnLogin->{Privileged} ) )
    {
        $user_info{'Privileged'} = 1;
    }

    # Populate fields with information from Unix /etc/passwd
    my ( $comments, $realname ) = ( getpwnam($user) )[ 5, 6 ];
    $user_info{'Comments'} = $comments if defined $comments;
    $user_info{'RealName'} = $realname if defined $realname;

    if ( my $user_additional_info = RT::Interface::Web::WebRemoteUserAdditionalInfo() ) {
        %user_info = ( %user_info, %$user_additional_info );
    }

    # and return the wad of stuff
    return {%user_info};
}

=head2 WebRemoteUserAdditionalInfo();

Get additional user information from environment variables.

=cut

sub WebRemoteUserAdditionalInfo {
    my $user_obj = RT::User->new(RT->SystemUser);
    my %user_info;
    if ( my %user_attributes_map = RT->Config->Get('WebRemoteUserAdditionalMapping') ) {
        for my $user_env ( keys %user_attributes_map ) {
            my $user_attr = $user_attributes_map{$user_env};
            my $value = RequestENV($user_env);
            unless ( defined $value ) {
                RT->Logger->debug("$user_env environment variable is not set, skipping");
                next;
            }
            if ( $user_attr eq 'EmailAddress' ) {
                $value = $user_obj->CanonicalizeEmailAddress($value);
            }
            $user_info{$user_attr} = $value;
        }
    } else {
        RT->Logger->debug("WebRemoteUserAdditionalMapping is not set, skipping");
        return;
    }
    return {%user_info};
}

sub MasonCacheCreatedDate {
    require File::Spec;
    return ( stat File::Spec->catdir( $RT::MasonDataDir, 'obj' ) )[9] // '';
}

sub HandleRequest {
    my $ARGS = shift;

    RT->SetCurrentInterface('Web');
    if (RT->Config->Get('DevelMode')) {
        require Module::Refresh;
        Module::Refresh->refresh;
    }
    else {
        my $mason_cache_created = MasonCacheCreatedDate();
        if ( $HTML::Mason::Commands::m->interp->{rt_mason_cache_created} ne $mason_cache_created ) {
            $HTML::Mason::Commands::m->interp->flush_code_cache;
            $HTML::Mason::Commands::m->clear_callback_cache;
            $HTML::Mason::Commands::m->interp->{rt_mason_cache_created} = $mason_cache_created;
        }
    }

    RT->Config->RefreshConfigFromDatabase();

    $HTML::Mason::Commands::r->content_type("text/html; charset=utf-8");

    $HTML::Mason::Commands::m->{'rt_base_time'} = [ Time::HiRes::gettimeofday() ];

    # Roll back any dangling transactions from a previous failed connection
    $RT::Handle->ForceRollback() if $RT::Handle and $RT::Handle->TransactionDepth;

    MaybeEnableSQLStatementLog();

    # avoid reentrancy, as suggested by masonbook
    local *HTML::Mason::Commands::session unless $HTML::Mason::Commands::m->is_subrequest;

    $HTML::Mason::Commands::m->autoflush( $HTML::Mason::Commands::m->request_comp->attr('AutoFlush') )
        if ( $HTML::Mason::Commands::m->request_comp->attr_exists('AutoFlush') );

    ValidateWebConfig();

    DecodeARGS($ARGS);
    local $HTML::Mason::Commands::DECODED_ARGS = $ARGS;
    PreprocessTimeUpdates($ARGS);

    if ( defined $ARGS->{ResultPage} && length $ARGS->{ResultPage}  ) {
        my $passed;
        my $page = $ARGS->{ResultPage};

        # Strip off web path
        if ( my $web_path = RT->Config->Get('WebPath') ) {
            $page =~ s!^$web_path!!;
        }

        for my $item (@RT::Interface::Web::WHITELISTED_RESULT_PAGES) {
            if ( ref $item eq 'Regexp' ) {
                $passed = 1 if $page =~ $item;
            }
            else {
                $passed = 1 if $page eq $item;
            }
            last if $passed;
        }

        if ( !$passed ) {
            RT->Logger->warning("ResultPage $ARGS->{ResultPage} is not whitelisted, ignoring");
            delete $ARGS->{ResultPage};
        }
    }

    InitializeMenu();
    MaybeShowInstallModePage();

    MaybeRebuildCustomRolesCache();
    RT->System->MaybeRebuildLifecycleCache();

    $HTML::Mason::Commands::m->comp( '/Elements/SetupSessionCookie', %$ARGS );
    SendSessionCookie();

    if ( _UserLoggedIn() ) {
        # make user info up to date
        $HTML::Mason::Commands::session{'CurrentUser'}
          ->Load( $HTML::Mason::Commands::session{'CurrentUser'}->id );
        undef $HTML::Mason::Commands::session{'CurrentUser'}->{'LangHandle'};
    }
    else {
        $HTML::Mason::Commands::session{'CurrentUser'} = RT::CurrentUser->new();
    }

    # Write changes back to persistent session
    RT::Interface::Web::Session::Set(
        Key   => 'CurrentUser',
        Value => $HTML::Mason::Commands::session{'CurrentUser'},
    );

    # attempt external auth
    $HTML::Mason::Commands::m->comp( '/Elements/DoAuth', %$ARGS )
        if @{ RT->Config->Get( 'ExternalAuthPriority' ) || [] };

    # Process session-related callbacks before any auth attempts
    $HTML::Mason::Commands::m->callback( %$ARGS, CallbackName => 'Session', CallbackPage => '/autohandler' );

    MaybeRejectPrivateComponentRequest();

    # Before MaybeShowNoAuthPage, which serves the /NoAuth/MFA/ pages
    ExpireStaleMFAPending() unless RT->Config->Get('DisableMFA');

    MaybeShowNoAuthPage($ARGS);

    # MFA enforcement must run after MaybeShowNoAuthPage so that the
    # /NoAuth/MFA/ pages themselves (Enroll, Verify, Reset) can be
    # served without being caught by the MFA redirect.
    MaybeForceMFAPage() unless RT->Config->Get('DisableMFA');
    MaybeForceExistingPasswordChange($ARGS);

    AttemptExternalAuth($ARGS) if RT->Config->Get('WebRemoteUserContinuous') or not _UserLoggedIn();

    _ForceLogout() unless _UserLoggedIn();

    # attempt external auth
    $HTML::Mason::Commands::m->comp( '/Elements/DoAuth', %$ARGS )
        if @{ RT->Config->Get( 'ExternalAuthPriority' ) || [] };

    AttemptTokenAuthentication($ARGS) unless _UserLoggedIn();

    # Process per-page authentication callbacks
    $HTML::Mason::Commands::m->callback( %$ARGS, CallbackName => 'Auth', CallbackPage => '/autohandler' );

    if ( $ARGS->{'NotMobile'} ) {
        RT::Interface::Web::Session::Set(
            Key   => 'NotMobile',
            Value => 1,
        );
    }

    unless ( _UserLoggedIn() ) {
        _ForceLogout();

        my $m = $HTML::Mason::Commands::m;

        # Authenticate if the user is trying to login via user/pass query args,
        # unless external auth already verified the password and MFA refused it
        my ( $authed, $msg );
        if ( my $mfa_msg = $m->notes('ExternalAuthMFARejected') ) {
            ( $authed, $msg ) = ( 0, $mfa_msg );
        }
        else {
            ( $authed, $msg ) = AttemptPasswordAuthentication($ARGS);
        }

        unless ($authed) {
            # REST urls get a special 401 response
            if ($m->request_comp->path =~ m{^/REST/\d+\.\d+/}) {
                $HTML::Mason::Commands::r->content_type("text/plain; charset=utf-8");
                $m->error_format("text");
                $m->out("RT/$RT::VERSION 401 Credentials required\n");
                $m->out("\n$msg\n") if $msg;
                $m->abort;
            }
            # Specially handle /index.html and /m/index.html so that we get a nicer URL
            elsif ( $m->request_comp->path =~ m{^(/m)?/index\.html$} ) {
                my $mobile = $1 ? 1 : 0;
                my $next   = SetNextPage($ARGS);
                $m->comp('/NoAuth/Login.html',
                    next    => $next,
                    actions => [$msg],
                    mobile  => $mobile);
                $m->abort;
            }
            else {
                TangentForLogin($ARGS, results => ($msg ? LoginError($msg) : undef));
            }
        }
    }

    $HTML::Mason::Commands::m->notes( 'SystemWarnings', [] );
    ExpandShortenerCode($ARGS);

    MaybeShowInterstitialCSRFPage($ARGS);

    # Process per-page global callbacks
    $HTML::Mason::Commands::m->callback( %$ARGS, CallbackName => 'Default', CallbackPage => '/autohandler' );

    ShowRequestedPage($ARGS);
    LogRecordedSQLStatements(RequestData => {
        Path => $HTML::Mason::Commands::m->request_path,
    });

    # Process per-page final cleanup callbacks
    $HTML::Mason::Commands::m->callback( %$ARGS, CallbackName => 'Final', CallbackPage => '/autohandler' );

    # Don't show the footer for htmx components
    if ( $HTML::Mason::Commands::m->request_path !~ /^(?:\/SelfService)?\/Views/ ) {
        $HTML::Mason::Commands::m->comp( '/Elements/Footer', %$ARGS );
    }

    if ( RT::Interface::Web::RequestENV('HTTP_HX_REQUEST') && $HTML::Mason::Commands::m->notes('HXUserWarnings') ) {
        my $data;
        if ( my $old_trigger = $HTML::Mason::Commands::r->headers_out->{'HX-Trigger'} ) {
            $data = JSON::decode_json($old_trigger);
        }
        push @{ $data->{userWarnings} ||= [] }, @{ $HTML::Mason::Commands::m->notes('HXUserWarnings') };
        $HTML::Mason::Commands::r->headers_out->{'HX-Trigger'} = EncodeJSON( $data, ascii => 1 );
    }
}

sub _ForceLogout {

    RT::Interface::Web::Session::Delete(
        Key => 'CurrentUser',
    );
}

sub _UserLoggedIn {
    if ( $HTML::Mason::Commands::session{CurrentUser} && $HTML::Mason::Commands::session{'CurrentUser'}->id ) {
        return 1;
    } else {
        return undef;
    }

}

=head2 LoginError ERROR

Pushes a login error into the Actions session store and returns the hash key.

=cut

sub LoginError {
    my $new = shift;
    my $key = Digest::MD5::md5_hex( rand(1024) );

    my @actions = @{ $HTML::Mason::Commands::session{"Actions"}->{$key} ||= [] };
    push @actions, $new;
    RT::Interface::Web::Session::Set(
        Key   => 'Actions',
        Value => \@actions,
    );

    return $key;
}

=head2 SetNextPage ARGSRef [PATH]

Intuits and stashes the next page in the session hash.  If PATH is
specified, uses that instead of the value of L<IntuitNextPage()>.  Returns
the hash value.

=cut

sub SetNextPage {
    my $ARGS = shift;
    my $next = $_[0] ? $_[0] : IntuitNextPage();
    my $hash = Digest::MD5::md5_hex($next . $$ . rand(1024));
    my $page = { url => $next };

    # If an explicit URL was passed and we didn't IntuitNextPage, then
    # IsPossibleCSRF below is almost certainly unrelated to the actual
    # destination.  Currently explicit next pages aren't used in RT, but the
    # API is available.
    if (not $_[0] and RT->Config->Get("RestrictReferrer")) {
        # This isn't really CSRF, but the CSRF heuristics are useful for catching
        # requests which may have unintended side-effects.
        my ($is_csrf, $msg, @loc) = IsPossibleCSRF($ARGS);
        if ($is_csrf) {
            RT->Logger->notice(
                "Marking original destination as having side-effects before redirecting for login.\n"
               ."Request: $next\n"
               ."Reason: " . HTML::Mason::Commands::loc($msg, @loc)
            );
            $page->{'HasSideEffects'} = [$msg, @loc];
        }
    }

    RT::Interface::Web::Session::Set(
        Key    => 'NextPage',
        SubKey => $hash,
        Value  => $page,
    );

    return $hash;
}

=head2 FetchNextPage HASHKEY

Returns the stashed next page hashref for the given hash.

=cut

sub FetchNextPage {
    my $hash = shift || "";
    RT::Interface::Web::Session::Load(
        Id => $HTML::Mason::Commands::session{'_session_id'},
    );

    return $HTML::Mason::Commands::session{'NextPage'}->{$hash};
}

=head2 RemoveNextPage HASHKEY

Removes the stashed next page for the given hash and returns it.

=cut

sub RemoveNextPage {
    my $hash = shift || "";
    my $return_hash = $HTML::Mason::Commands::session{'NextPage'}->{$hash};
    RT::Interface::Web::Session::Delete(
        Key    => 'NextPage',
        SubKey => $hash,
    );
    return $return_hash;
}

=head2 TangentForLogin ARGSRef [HASH]

Redirects to C</NoAuth/Login.html>, setting the value of L<IntuitNextPage> as
the next page.  Takes a hashref of request %ARGS as the first parameter.
Optionally takes all other parameters as a hash which is dumped into query
params.

=cut

sub TangentForLogin {
    my $login = TangentForLoginURL(@_);
    Redirect( RT->Config->Get('WebBaseURL') . $login );
}

=head2 TangentForLoginURL [HASH]

Returns a URL suitable for tangenting for login.  Optionally takes a hash which
is dumped into query params.

=cut

sub TangentForLoginURL {
    my $ARGS  = shift;
    my $hash  = SetNextPage($ARGS);
    my %query = (@_, next => $hash);

    $query{mobile} = 1
        if $HTML::Mason::Commands::m->request_comp->path =~ m{^/m(/|$)};

    my $login = RT->Config->Get('WebPath') . '/NoAuth/Login.html?';
    $login .= $HTML::Mason::Commands::m->comp('/Elements/QueryString', %query);
    return $login;
}

=head2 TangentForLoginWithError ERROR

Localizes the passed error message, stashes it with L<LoginError> and then
calls L<TangentForLogin> with the appropriate results key.

=cut

sub TangentForLoginWithError {
    my $ARGS = shift;
    my $key  = LoginError(HTML::Mason::Commands::loc(@_));
    TangentForLogin( $ARGS, results => $key );
}

=head2 IntuitNextPage

Attempt to figure out the path to which we should return the user after a
tangent.  The current request URL is used, or failing that, the C<WebURL>
configuration variable.

=cut

sub IntuitNextPage {
    my $req_uri;

    # This includes any query parameters.  Redirect will take care of making
    # it an absolute URL.
    if (RequestENV('REQUEST_URI')) {
        $req_uri = RequestENV('REQUEST_URI');

        # collapse multiple leading slashes so the first part doesn't look like
        # a hostname of a schema-less URI
        $req_uri =~ s{^/+}{/};
    }

    my $next = defined $req_uri ? $req_uri : RT->Config->Get('WebURL');

    # sanitize $next
    my $uri = URI->new($next);

    # You get undef scheme with a relative uri like "/Search/Build.html"
    unless (!defined($uri->scheme) || $uri->scheme eq 'http' || $uri->scheme eq 'https') {
        $next = RT->Config->Get('WebURL');
    }

    # Make sure we're logging in to the same domain
    # You can get an undef authority with a relative uri like "index.html"
    my $uri_base_url = URI->new(RT->Config->Get('WebBaseURL'));
    unless (!defined($uri->authority) || $uri->authority eq $uri_base_url->authority) {
        $next = RT->Config->Get('WebURL');
    }

    return $next;
}

=head2 MaybeShowInstallModePage 

This function, called exclusively by RT's autohandler, dispatches
a request to RT's Installation workflow, only if Install Mode is enabled in the configuration file.

If it serves a page, it stops mason processing. Otherwise, mason just keeps running through the autohandler

=cut 

sub MaybeShowInstallModePage {
    return unless RT->InstallMode;

    my $m = $HTML::Mason::Commands::m;
    if ( $m->base_comp->path =~ RT->Config->Get('WebNoAuthRegex') ) {
        $m->call_next();
    } elsif ( $m->request_comp->path !~ m{^(/+)Install/} ) {
        RT::Interface::Web::Redirect( RT->Config->Get('WebURL') . "Install/index.html" );
    } else {
        $m->call_next();
    }
    $m->abort();
}

=head2 MaybeShowNoAuthPage  \%ARGS

This function, called exclusively by RT's autohandler, dispatches
a request to the page a user requested (but only if it matches the "noauth" regex.

If it serves a page, it stops mason processing. Otherwise, mason just keeps running through the autohandler

=cut 

sub MaybeShowNoAuthPage {
    my $ARGS = shift;

    my $m = $HTML::Mason::Commands::m;

    return unless $m->base_comp->path =~ RT->Config->Get('WebNoAuthRegex');

    # Don't show the login page to logged in users
    Redirect(RT->Config->Get('WebURL'))
        if $m->base_comp->path eq '/NoAuth/Login.html' and _UserLoggedIn();

    # MFA pages are not available when MFA is disabled
    Redirect( RT->Config->Get('WebURL') )
        if $m->base_comp->path =~ m{^/NoAuth/MFA/} and RT->Config->Get('DisableMFA');

    # If it's a noauth file, don't ask for auth.
    $m->comp( { base_comp => $m->request_comp }, $m->fetch_next, %$ARGS );
    $m->abort;
}

=head2 ExpireStaleMFAPending

Discards the pending MFA state set by L</ApplyMFAPolicy> once it is older
than C<$RT::MFA::TOTP::PENDING_TIMEOUT>, or once the user is disabled or
gone, so an abandoned password step can't be completed later.

=cut

sub ExpireStaleMFAPending {
    my $session    = \%HTML::Mason::Commands::session;
    my $pending_id = $session->{MFAPendingUserID} or return;
    require RT::MFA::TOTP;

    my $user = RT::User->new( RT->SystemUser );
    $user->Load($pending_id);

    my $reason;
    if ( !$user->Id || $user->Disabled ) {
        $reason = 'user is missing or disabled';
    }
    elsif ( time - ( $session->{MFAPendingAt} || 0 ) > $RT::MFA::TOTP::PENDING_TIMEOUT ) {
        $reason = 'timed out';
    }
    return unless $reason;

    RT->Logger->info("Discarding pending MFA login for user #$pending_id: $reason");
    RT::Interface::Web::Session::Delete( Key => $_ )
        for qw/MFAPendingUserID MFAPendingAt MFAPendingNext MFAPendingPasswordViolation MFAPendingTOTPSecret/;
}

=head2 MaybeForceMFAPage

If a session has C<MFAPendingUserID> set (password auth passed but TOTP
not yet verified), redirect any non-NoAuth request to the appropriate
MFA page. Called from the autohandler before other auth checks.

=cut

sub MaybeForceMFAPage {
    my $pending_id = $HTML::Mason::Commands::session{MFAPendingUserID} or return;

    # REMOTE_USER sessions handle auth externally; skip MFA enforcement
    return if $HTML::Mason::Commands::session{'WebExternallyAuthed'};

    # Use base_comp->path for the canonical Mason component path, matching
    # MaybeShowNoAuthPage. $r->path_info is un-normalized and may include
    # the WebPath prefix on non-root deployments.
    my $path = $HTML::Mason::Commands::m->base_comp->path;

    # Skip non-page requests that may be triggered by the browser in the
    # background; redirecting them would regenerate the CSRF nonce and
    # invalidate the form. Match exact prefixes only.
    return if $path =~ m{^/\.well-known/};

    # Load the user to determine whether to send to enroll or verify
    my $user = RT::User->new( RT->SystemUser );
    $user->Load($pending_id);

    if ( $user->Id && !$user->TOTPEnrolled ) {
        Redirect( RT->Config->Get('WebURL') . 'NoAuth/MFA/Enroll.html' );
    }
    else {
        Redirect( RT->Config->Get('WebURL') . 'NoAuth/MFA/Verify.html' );
    }
}

=head2 MaybeForceExistingPasswordChange

If C<$ExistingPasswordPolicyAction> is C<force> and the current session
has C<ExistingPasswordPolicyViolation> set, redirect any non-NoAuth,
non-compliance-page request to the appropriate compliance-change page.
Stashes the originally-requested URL in C<ExistingPasswordPolicyChangeNext>
so the compliance page can return the user there after a successful
change.

Requests under C</REST/> are handled separately: rather than redirecting
an API client to an HTML page, we abort with a plain-text 401 carrying
the policy-violation message.

=cut

sub MaybeForceExistingPasswordChange {
    my $ARGS = shift;

    return unless _UserLoggedIn();
    return unless RT->Config->Get('ExistingPasswordPolicyAction') eq 'force';
    return unless $HTML::Mason::Commands::session{ExistingPasswordPolicyViolation};

    my $path = $HTML::Mason::Commands::m->base_comp->path;

    # Allow the compliance pages themselves, and background asset requests through.
    return if $path eq '/Prefs/ExistingPasswordChange.html';
    return if $path eq '/SelfService/ExistingPasswordChange.html';
    return if $path =~ m{^/\.well-known/};

    # REST: reject with a plain-text 401 instead of redirecting an API
    # client to an HTML compliance page it cannot render.
    if ( $path =~ m{^/REST/\d+\.\d+/} ) {
        my $m   = $HTML::Mason::Commands::m;
        my $msg = HTML::Mason::Commands::loc(
            'Your password no longer meets the current password policy. Log in via the web interface to update it.'
        );
        RT->Logger->error(
            "REST request rejected for @{[$HTML::Mason::Commands::session{CurrentUser}->Name]}: "
                . "existing password violates policy" );
        $HTML::Mason::Commands::r->content_type("text/plain; charset=utf-8");
        $HTML::Mason::Commands::r->status(401);
        $m->error_format("text");
        $m->out("RT/$RT::VERSION 401 Credentials required\n\n$msg\n");
        $m->abort;
    }

    my $user_obj = $HTML::Mason::Commands::session{CurrentUser}->UserObj;
    my $target
        = $user_obj->Privileged
        ? '/Prefs/ExistingPasswordChange.html'
        : '/SelfService/ExistingPasswordChange.html';

    my ($is_csrf) = RT->Config->Get('RestrictReferrer') ? IsPossibleCSRF($ARGS) : 0;
    if ($is_csrf) {
        RT::Interface::Web::Session::Delete( Key => 'ExistingPasswordPolicyChangeNext' );
    }
    elsif ( $path ne $target ) {
        # REQUEST_URI keeps the query string; strip URL-param credentials so
        # the post-change redirect doesn't replay them.
        my $next = RequestENV('REQUEST_URI');
        if ( defined $next ) {
            $next =~ s{^/+}{/};
            my $uri = URI->new($next);
            if ( defined $uri->query_param('user') && defined $uri->query_param('pass') ) {
                $uri->query_param_delete('user');
                $uri->query_param_delete('pass');
            }
            $next = $uri->as_string;
        }
        else {
            $next = $path;
        }
        RT::Interface::Web::Session::Set( Key => 'ExistingPasswordPolicyChangeNext', Value => $next );
    }

    Redirect( RT->Config->Get('WebURL') . substr( $target, 1 ) );
}

=head2 MaybeRejectPrivateComponentRequest

This function will reject calls to private components, like those under
C</Elements>. If the requested path is a private component then we will
abort with a C<403> error.

=cut

sub MaybeRejectPrivateComponentRequest {
    my $m = $HTML::Mason::Commands::m;
    my $path = $m->request_comp->path;

    # We do not check for dhandler here, because requesting our dhandlers
    # directly is okay. Mason will invoke the dhandler with a dhandler_arg of
    # 'dhandler'.

    if ($path =~ m{
            / # leading slash
            ( Elements    |
              _elements   | # mobile UI
              Callbacks   |
              Widgets     |
              autohandler | # requesting this directly is suspicious
              l (_unsafe)? ) # loc component
            ( $ | / ) # trailing slash or end of path
        }xi) {
            $m->abort(403);
    }

    return;
}

sub InitializeMenu {
    $HTML::Mason::Commands::m->notes('menu', RT::Interface::Web::Menu->new());
    $HTML::Mason::Commands::m->notes('page-menu', RT::Interface::Web::Menu->new());
    $HTML::Mason::Commands::m->notes('page-widgets', RT::Interface::Web::Menu->new());

}


=head2 ShowRequestedPage  \%ARGS

This function, called exclusively by RT's autohandler, dispatches
a request to the page a user requested (making sure that unprivileged users
can only see self-service pages.

=cut 

sub ShowRequestedPage {
    my $ARGS = shift;

    my $m = $HTML::Mason::Commands::m;

    # Ensure that the cookie that we send is up-to-date, in case the
    # session-id has been modified in any way
    SendSessionCookie();

    # precache all system level rights for the current user
    $HTML::Mason::Commands::session{CurrentUser}->PrincipalObj->HasRights( Object => RT->System );

    if ( $HTML::Mason::Commands::r->path_info =~ m{^(/+)User/Prefs.html} ) {
        RT->Deprecated(
            Message => '/User/Prefs.html is deprecated',
            Instead => "/Prefs/AboutMe.html",
            Stack   => 0,
        );
        RT::Interface::Web::Redirect( RT->Config->Get('WebURL') . 'Prefs/AboutMe.html' );
    }

    # If the user isn't privileged, they can only see SelfService
    unless ( $HTML::Mason::Commands::session{'CurrentUser'}->Privileged ) {

        # if the user is trying to access a ticket, redirect them
        if ( $m->request_comp->path =~ m{^(/+)Ticket/Display.html} && $ARGS->{'id'} ) {
            RT::Interface::Web::Redirect( RT->Config->Get('WebURL') . "SelfService/Display.html?id=" . $ARGS->{'id'} );
        }

        # otherwise, drop the user at the SelfService default page
        elsif ( $m->base_comp->path !~ RT->Config->Get('SelfServiceRegex') ) {
            RT::Interface::Web::Redirect( RT->Config->Get('WebURL') . "SelfService/" );
        }

        # if user is in SelfService dir let him do anything
        else {
            $m->comp( { base_comp => $m->request_comp }, $m->fetch_next, %$ARGS );
        }
    } else {
        $m->comp( { base_comp => $m->request_comp }, $m->fetch_next, %$ARGS );
    }

}

sub AttemptExternalAuth {
    my $ARGS = shift;

    return unless ( RT->Config->Get('WebRemoteUserAuth') );

    my $user = $ARGS->{user};
    my $m    = $HTML::Mason::Commands::m;

    my $logged_in_external_user = _UserLoggedIn() && $HTML::Mason::Commands::session{'WebExternallyAuthed'};

    # If RT is configured for external auth, let's go through and get REMOTE_USER

    # Do we actually have a REMOTE_USER or equivalent?  We only check auth if
    # 1) we have no logged in user, or 2) we have a user who is externally
    # authed.  If we have a logged in user who is internally authed, don't
    # check remote user otherwise we may log them out.
    if (RT::Interface::Web::WebCanonicalizeInfo()
        and (not _UserLoggedIn() or $logged_in_external_user) )
    {
        $user = RT::Interface::Web::WebCanonicalizeInfo();
        my $load_method = RT->Config->Get('WebRemoteUserGecos') ? 'LoadByGecos' : 'Load';

        my $next = RemoveNextPage($ARGS->{'next'});
           $next = $next->{'url'} if ref $next;
        InstantiateNewSession() unless _UserLoggedIn;
        $HTML::Mason::Commands::session{'CurrentUser'} = RT::CurrentUser->new();
        $HTML::Mason::Commands::session{'CurrentUser'}->$load_method($user);

        RT::Interface::Web::Session::Set(
            Key   => 'CurrentUser',
            Value => $HTML::Mason::Commands::session{'CurrentUser'},
        );

        if ( RT->Config->Get('WebRemoteUserAutocreate') and not _UserLoggedIn() ) {

            # Create users on-the-fly
            my $UserObj = RT::User->new(RT->SystemUser);
            my ( $val, $msg ) = $UserObj->Create(
                %{ ref RT->Config->Get('UserAutocreateDefaultsOnLogin') ? RT->Config->Get('UserAutocreateDefaultsOnLogin') : {} },
                Name  => $user,
                Gecos => $user,
            );

            if ($val) {

                # now get user specific information, to better create our user.
                my $new_user_info = RT::Interface::Web::WebRemoteUserAutocreateInfo($user);

                # set the attributes that have been defined.
                foreach my $attribute ( $UserObj->WritableAttributes, qw(Privileged Disabled) ) {
                    $m->callback(
                        Attribute    => $attribute,
                        User         => $user,
                        UserInfo     => $new_user_info,
                        CallbackName => 'NewUser',
                        CallbackPage => '/autohandler'
                    );
                    my $method = "Set$attribute";
                    if ( defined $new_user_info->{$attribute}
                        && ( $UserObj->$attribute // '' ) ne $new_user_info->{$attribute} )
                    {
                        my ( $ok, $msg ) = $UserObj->$method( $new_user_info->{$attribute} );
                        if ( $ok ) {
                            RT->Logger->info("Set $user $attribute to $new_user_info->{$attribute}");
                        }
                        else {
                            RT->Logger->error("Couldn't set $user $attribute to $new_user_info->{$attribute}: $msg");
                        }
                    }
                }
                $HTML::Mason::Commands::session{'CurrentUser'}->Load($user);
                RT::Interface::Web::Session::Set(
                    Key   => 'CurrentUser',
                    Value => $HTML::Mason::Commands::session{'CurrentUser'},
                );
            } else {
                RT->Logger->error("Couldn't auto-create user '$user' when attempting WebRemoteUser: $msg");
                AbortExternalAuth( Error => "UserAutocreateDefaultsOnLogin" );
            }
        } elsif ( _UserLoggedIn() ) {
            # Check if the user was already logged and this might be external
            # login REMOTE_USER auth re-check, since $logged_in_external_user
            # is set to 1 if the user was already authenticated externally
            # In this case we might want to update user attributes from environment
            # variables
            unless ($logged_in_external_user) {
                if ( my $user_additional_info = RT::Interface::Web::WebRemoteUserAdditionalInfo() ) {
                    my $UserObj = RT::User->new( RT->SystemUser );
                    $UserObj->Load( $HTML::Mason::Commands::session{'CurrentUser'}->UserObj->id );
                    my @fields = sort keys %$user_additional_info;
                    for my $attribute (@fields) {
                        if ( ( $UserObj->$attribute // '' ) ne $user_additional_info->{$attribute} ) {
                            my $method = "Set$attribute";
                            my ( $ok, $msg ) = $UserObj->$method( $user_additional_info->{$attribute} );
                            if ( $ok ) {
                                RT->Logger->info("Set $user $attribute to $user_additional_info->{$attribute}");
                            }
                            else {
                                RT->Logger->error(
                                    "Couldn't set $user $attribute to $user_additional_info->{$attribute}: $msg");
                            }
                        }
                    }
                    $HTML::Mason::Commands::session{'CurrentUser'}
                        ->Load( $HTML::Mason::Commands::session{'CurrentUser'}->id );
                    undef $HTML::Mason::Commands::session{'CurrentUser'}->{'LangHandle'};
                }
            }
        }

        if ( _UserLoggedIn() ) {
            RT->Logger->info("Session created from REMOTE_USER for user $user from " . ( RequestENV('HTTP_X_FORWARDED_FOR') || RequestENV('REMOTE_ADDR')) );

            RT::Interface::Web::Session::Set(
                Key   => 'WebExternallyAuthed',
                Value => 1,
            );

            $m->callback( %$ARGS, CallbackName => 'ExternalAuthSuccessfulLogin', CallbackPage => '/autohandler' );
            # It is possible that we did a redirect to the login page,
            # if the external auth allows lack of auth through with no
            # REMOTE_USER set, instead of forcing a "permission
            # denied" message.  Honor the $next.
            Redirect($next) if $next;
            # Unlike AttemptPasswordAuthentication below, we do not
            # force a redirect to / if $next is not set -- otherwise,
            # straight-up external auth would always redirect to /
            # when you first hit it.
        } else {
            # Couldn't auth with the REMOTE_USER provided because an RT
            # user doesn't exist and we're configured not to create one.
            RT->Logger->error("Couldn't find internal user for '$user' when attempting WebRemoteUser and RT is not configured for auto-creation. Refer to `perldoc $RT::BasePath/docs/authentication.pod` if you want to allow auto-creation.");
            AbortExternalAuth(
                Error => "NoInternalUser",
                User  => $user,
            );
        }
    }
    elsif ($logged_in_external_user) {
        # The logged in external user was deauthed by the auth system and we
        # should kick them out.
        AbortExternalAuth( Error => "Deauthorized" );
    }
    elsif (not RT->Config->Get('WebFallbackToRTLogin')) {
        # Abort if we don't want to fallback internally
        AbortExternalAuth( Error => "NoRemoteUser" );
    }
}

sub AbortExternalAuth {
    my %args  = @_;
    my $error = $args{Error} ? "/Errors/WebRemoteUser/$args{Error}" : undef;
    my $m     = $HTML::Mason::Commands::m;
    my $r     = $HTML::Mason::Commands::r;

    _ForceLogout();

    RedirectBoostedRequest() if RequestENV('REQUEST_METHOD') eq 'GET';

    # Clear the decks, not that we should have partial content.
    $m->clear_buffer;

    $r->status(403);
    $m->comp($error, %args)
        if $error and $m->comp_exists($error);

    # Return a 403 Forbidden or we may fallback to a login page with no form
    $m->abort(403);
}

sub AttemptPasswordAuthentication {
    my $ARGS = shift;
    return unless defined $ARGS->{user} && defined $ARGS->{pass};

    # Check RestrictLoginReferrer before authentication happens, so that a
    # login which is not allowed never creates a session. /Elements/DoAuth
    # does the same for the passwords external auth validates itself.

    if ( RT->Config->Get('RestrictLoginReferrer') and not IsLoginPageReferer() ) {
        RT->Logger->error( "REJECTED LOGIN for @{[$ARGS->{user}]} from @{[RequestENV('REMOTE_ADDR')]}: "
                . "not from RT's login page (Referrer: @{[RequestENV('HTTP_REFERER') || 'none']})" );
        return (0, HTML::Mason::Commands::loc("Use RT's login page to log in"));
    }

    my $user_obj = RT::CurrentUser->new();
    $user_obj->Load( $ARGS->{user} );

    # Load the RT system user as well to avoid timing side channel
    my $system_user = RT::CurrentUser->new();
    $system_user->Load(1);    # User with ID 1 should always exist!

    my $m = $HTML::Mason::Commands::m;

    my $remote_addr = RequestENV('HTTP_X_FORWARDED_FOR') || RequestENV('REMOTE_ADDR');
    unless ( $user_obj->id && $user_obj->IsPassword( $ARGS->{pass} ) ) {
        if (!$user_obj->id) {
            # Avoid timing side channel... always run IsPassword
            $system_user->IsPassword( $ARGS->{pass} );
        }
        $RT::Logger->error("FAILED LOGIN for @{[$ARGS->{user}]} from $remote_addr");
        $m->callback( %$ARGS, CallbackName => 'FailedLogin', CallbackPage => '/autohandler' );
        return (0, HTML::Mason::Commands::loc('Your username or password is incorrect'));
    }
    else {
        # PostLoadCheck guarantees 'ignore', 'notify' or 'force'
        my $existing_action   = RT->Config->Get('ExistingPasswordPolicyAction');
        my $password_violates = 0;
        if ( $existing_action ne 'ignore' ) {
            my ($ok) = $user_obj->ValidatePassword( $ARGS->{pass} );
            $password_violates = !$ok;
        }

        # REST clients can't reach the compliance page
        if (   $password_violates
            && $existing_action eq 'force'
            && $m->request_comp->path =~ m{^/REST/} )
        {
            RT->Logger->error("REST login rejected for @{[$ARGS->{user}]}: existing password violates policy");
            $m->callback( %$ARGS, CallbackName => 'FailedLogin', CallbackPage => '/autohandler' );
            return (
                0,
                HTML::Mason::Commands::loc(
                    'Your password no longer meets the current password policy. Log in via the web interface to update it.'
                )
            );
        }

        my ( $ret, $msg ) = ApplyMFAPolicy(
            User             => $user_obj,
            ARGS             => $ARGS,
            PasswordViolates => $password_violates,
        );
        return ( 0, $msg ) unless $ret;

        RT->Logger->info("Successful login for @{[$ARGS->{user}]} from $remote_addr");

        # No MFA required: complete login normally. It's important to nab the next
        # page from the session before we blow the session away
        my $next = RemoveNextPage( $ARGS->{'next'} );
           $next = $next->{'url'} if ref $next;

        InstantiateNewSession();

        RT::Interface::Web::Session::Set(
            Key   => 'CurrentUser',
            Value => $user_obj,
        );

        # The notice is one-shot (PageLayout deletes it); the violation flag
        # persists and drives the force gate.
        if ($password_violates) {
            RT::Interface::Web::Session::Set( Key => 'ExistingPasswordPolicyViolation', Value => 1 );
            if ( $existing_action eq 'notify' ) {
                RT::Interface::Web::Session::Set( Key => 'ExistingPasswordPolicyNotice', Value => 1 );
            }
        }

        $m->callback(
            %$ARGS, CallbackName => 'SuccessfulLogin',
            CallbackPage => '/autohandler', RedirectTo => \$next
        );

        # Really the only time we don't want to redirect here is if we were
        # passed user and pass as query params in the URL.
        if ($next) {
            Redirect($next);
        }
        elsif ( $ARGS->{'next'} ) {
            # Invalid hash, but still wants to go somewhere, take them to /
            Redirect( RT->Config->Get('WebURL') );
        }

        # URL-param logins (?user=&pass=) don't redirect, so gate now or the
        # requested page renders before the gate runs.
        MaybeForceExistingPasswordChange($ARGS);

        return ( 1, HTML::Mason::Commands::loc('Logged in') );
    }
}

=head2 ApplyMFAPolicy User => $user, ARGS => \%ARGS, Next => $url, PasswordViolates => 0|1

Call after a user's password has been verified, before logging them in.
If the user's effective MFA policy applies, starts a pending MFA session
and redirects to the enroll or verify page.

C<Next> is the URL to go to once MFA succeeds. If not given, it's taken
from the session's next page for C<< $ARGS->{next} >>.

Returns C<(1)> if MFA does not apply and the caller should log the user
in. Returns C<(0, $message)> if the login must be refused: a REST login
when MFA applies, or a user locked out of MFA.

=cut

sub ApplyMFAPolicy {
    my %args = (
        User             => undef,
        ARGS             => {},
        Next             => undef,
        PasswordViolates => 0,
        @_,
    );
    my $user_obj = $args{User};
    my $ARGS     = $args{ARGS};

    return 1 if RT->Config->Get('DisableMFA');

    my $m           = $HTML::Mason::Commands::m;
    my $remote_addr = RequestENV('HTTP_X_FORWARDED_FOR') || RequestENV('REMOTE_ADDR');
    my $mode        = $user_obj->EffectiveMFAPolicy->{Mode} // 'Off';

    my $enrolled = $user_obj->TOTPEnrolled;

    # REST API: reject username+password when MFA applies
    if (   ( $mode eq 'Required' || ( $mode eq 'Optional' && $enrolled ) )
        && $m->request_comp->path =~ m{^/REST/} )
    {
        RT->Logger->error("REST login rejected for @{[$ARGS->{user}]}: MFA required, use an auth token");
        $m->callback( %$ARGS, CallbackName => 'FailedLogin', CallbackPage => '/autohandler' );
        return ( 0,
            HTML::Mason::Commands::loc('MFA is required for your account. Use an authentication token for API access.')
        );
    }

    return 1 if $mode eq 'Off' || ( $mode eq 'Optional' && !$enrolled );

    # Refuse to start a new pending session while the user is locked out,
    # so the per-user counter cannot be reset by repeated logins. Return
    # the same generic credential failure to avoid leaking lockout state to
    # an unauthenticated attacker.
    my ($mfa_locked) = $user_obj->IsMFALockedOut;
    if ($mfa_locked) {
        RT->Logger->warning("Login blocked for @{[$ARGS->{user}]} from $remote_addr: MFA lockout active");
        $m->callback( %$ARGS, CallbackName => 'FailedLogin', CallbackPage => '/autohandler' );
        return ( 0, HTML::Mason::Commands::loc('Your username or password is incorrect') );
    }

    my $next = $args{Next} // RemoveNextPage( $ARGS->{'next'} );
       $next = ref $next ? $next->{'url'} : $next;

    RT->Logger->info("Password accepted for @{[$ARGS->{user}]} from $remote_addr; MFA verification pending");

    InstantiateNewSession();
    RT::Interface::Web::Session::Set( Key => 'MFAPendingUserID', Value => $user_obj->Id );
    RT::Interface::Web::Session::Set( Key => 'MFAPendingAt',     Value => time );
    RT::Interface::Web::Session::Set( Key => 'MFAPendingNext',   Value => $next );

    # Verify/Enroll restore this after MFA succeeds
    RT::Interface::Web::Session::Set( Key => 'MFAPendingPasswordViolation', Value => 1 ) if $args{PasswordViolates};

    if ( $mode eq 'Required' && !$enrolled ) {
        Redirect( RT->Config->Get('WebURL') . 'NoAuth/MFA/Enroll.html' );
    }
    else {
        Redirect( RT->Config->Get('WebURL') . 'NoAuth/MFA/Verify.html' );
    }
}

sub AttemptTokenAuthentication {
    my $ARGS = shift;
    my ($pass, $user) = ('', '');
    if ((RequestENV('HTTP_AUTHORIZATION')||'') =~ /^token (.*)$/i) {
        $pass ||= $1;
        my ($user_obj, $token) = RT::Authen::Token->UserForAuthString($pass, $user);
        if ( $user_obj ) {
            # log in
            my $remote_addr = RequestENV('HTTP_X_FORWARDED_FOR') || RequestENV('REMOTE_ADDR');
            $RT::Logger->info("Successful login for @{[$user_obj->Name]} from $remote_addr using authentication token #@{[$token->Id]} (\"@{[$token->Description]}\")");

            # It's important to nab the next page from the session before we blow
            # the session away
            my $next = RT::Interface::Web::RemoveNextPage($ARGS->{'next'});
            $next = $next->{'url'} if ref $next;

            RT::Interface::Web::InstantiateNewSession();
            RT::Interface::Web::Session::Set(
                Key   => 'CurrentUser',
                Value => $user_obj,
            );

            # Really the only time we don't want to redirect here is if we were
            # passed user and pass as query params in the URL.
            if ($next) {
                RT::Interface::Web::Redirect($next);
            }
            elsif ($ARGS->{'next'}) {
                # Invalid hash, but still wants to go somewhere, take them to /
                RT::Interface::Web::Redirect(RT->Config->Get('WebURL'));
            }
        }
    }
}


=head2 LoadSessionFromCookie

Load or setup a session cookie for the current user.

=cut

sub _SessionCookieName {
    my $cookiename = "RT_SID_" . RT->Config->Get('rtname');
    $cookiename .= "." . RequestENV('SERVER_PORT') if RequestENV('SERVER_PORT');
    return $cookiename;
}

sub LoadSessionFromCookie {

    my %cookies       = CGI::Cookie->parse(RequestENV('HTTP_COOKIE'));
    my $cookiename    = _SessionCookieName();
    my $SessionCookie = ( $cookies{$cookiename} ? $cookies{$cookiename}->value : undef );

    RT::Interface::Web::Session::Load(
        Id => $SessionCookie,
    );

    unless ( $SessionCookie && $HTML::Mason::Commands::session{'_session_id'} eq $SessionCookie ) {
        InstantiateNewSession();
    }
    if ( int RT->Config->Get('AutoLogoff') ) {
        my $now = int( time / 60 );
        my $last_update = $HTML::Mason::Commands::session{'_session_last_update'} || 0;

        if ( $last_update && ( $now - $last_update - RT->Config->Get('AutoLogoff') ) > 0 ) {
            InstantiateNewSession();
        }

        # save session on each request when AutoLogoff is turned on
        if ( $now != $last_update ) {
            RT::Interface::Web::Session::Set(
                Key   => '_session_last_update',
                Value => $now,
            );
        }
    }
}

sub InstantiateNewSession {
    # Starting a new session, so clear out any existing one
    RT::Interface::Web::Session::Delete();

    RT::Interface::Web::Session::Load(
        Id => undef,
    );

    SendSessionCookie();
}

sub SendSessionCookie {
    my $cookie = CGI::Cookie->new(
        -name     => _SessionCookieName(),
        -value    => $HTML::Mason::Commands::session{_session_id},
        -path     => RT->Config->Get('WebPath'),
        -samesite => RT->Config->Get('WebSameSiteCookies'),
        -secure   => ( RT->Config->Get('WebSecureCookies') ? 1 : 0 ),
        -httponly => ( RT->Config->Get('WebHttpOnlyCookies') ? 1 : 0 ),
    );

    $HTML::Mason::Commands::r->err_headers_out->{'Set-Cookie'} = $cookie->as_string;
}

=head2 GetWebURLFromRequest

People may use different web URLs instead of C<$WebURL> in config.
Return the web URL current user is using.

=cut

sub GetWebURLFromRequest {

    my $uri = URI->new( RT->Config->Get('WebURL') );

    $uri->scheme(RequestENV('psgi.url_scheme') || 'http');

    # [rt3.fsck.com #12716] Apache recommends use of $SERVER_HOST
    $uri->host( RequestENV('SERVER_HOST') || RequestENV('HTTP_HOST') || RequestENV('SERVER_NAME') );
    $uri->port( RequestENV('SERVER_PORT') );
    return "$uri"; # stringify to be consistent with WebURL in config
}

=head2 Redirect URL

This routine tells the current user's browser to redirect to URL.  
Additionally, it unties the user's currently active session, helping to avoid 
A bug in Apache::Session 1.81 and earlier which clobbers sessions if we try to use 
a cached DBI statement handle twice at the same time.

=cut

sub Redirect {
    my $redir_to = shift;
    my $uri        = URI->new($redir_to);
    my $server_uri = URI->new( RT->Config->Get('WebURL') );

    # Make relative URIs absolute from the server host and scheme
    $uri->scheme($server_uri->scheme) if not defined $uri->scheme;
    if (not defined $uri->host) {
        $uri->host($server_uri->host);
        $uri->port($server_uri->port);
    }

    # If the user is coming in via a non-canonical
    # hostname, don't redirect them to the canonical host,
    # it will just upset them (and invalidate their credentials)
    # don't do this if $RT::CanonicalizeRedirectURLs is true
    if (   !RT->Config->Get('CanonicalizeRedirectURLs')
        && $uri->host eq $server_uri->host
        && $uri->port eq $server_uri->port )
    {
        my $env_uri = URI->new(GetWebURLFromRequest());
        $uri->scheme($env_uri->scheme);
        $uri->host($env_uri->host);
        $uri->port($env_uri->port);
    }

    if ( RequestENV('HTTP_HX_REQUEST') ) {

        # For htmx boosted requests, skip intermediate redirect responses and render final output if possible.
        if ( RequestENV('HTTP_HX_BOOSTED') ) {
            my $path = $uri->path;
            if ( my $prefix = RT->Config->Get('WebPath') ) {
                $path =~ s!^$prefix!!;
            }

            if ( $HTML::Mason::Commands::m->comp_exists($path) ) {
                # request_path is inferred from request_comp
                $HTML::Mason::Commands::m->{request_comp} = $HTML::Mason::Commands::m->fetch_comp($path);
                $HTML::Mason::Commands::m->{request_args} = [ $uri->query_form ];
                # $r->{query} contains the CGI::PSGI object
                $HTML::Mason::Commands::r->{query}->path_info($path);
                $HTML::Mason::Commands::r->{query}->env->{REQUEST_URI} = $uri->path_query;
                $HTML::Mason::Commands::r->{query}->env->{REQUEST_METHOD} = 'GET';
                $HTML::Mason::Commands::r->headers_out->{'HX-Push-Url'} = "$uri";
                my $args = $uri->query_form_hash;
                DecodeARGS($args);

                unless ( RT->InstallMode ) {
                    RT->System->MaybeRebuildLifecycleCache();
                    ExpandShortenerCode($args);
                }
                local $HTML::Mason::Commands::DECODED_ARGS = $args;
                $HTML::Mason::Commands::m->comp( $path,              %$args );
                $HTML::Mason::Commands::m->comp( '/Elements/Footer', %$args );
                $HTML::Mason::Commands::m->abort();
            }
        }

        # For htmx we need to return 200 and set HX-Location.
        # Without this, the new page can try to load inside of a section of
        # the current page.
        $HTML::Mason::Commands::r->status(200);
        $HTML::Mason::Commands::r->headers_out->{'HX-Location'} = EncodeJSON(
            {
                path   => "$uri",
                select => '.main-container',
                swap   => 'outerHTML show:top',
                target => '.main-container',
            }
        );
    }
    else {
        # not sure why, but on some systems without this call mason doesn't
        # set status to 302, but 200 instead and people see blank pages
        $HTML::Mason::Commands::r->status(302);

        # Perlbal expects a status message, but Mason's default redirect status
        # doesn't provide one. See also rt.cpan.org #36689.
        $HTML::Mason::Commands::m->redirect( $uri->canonical, "302 Found" );
    }

    $HTML::Mason::Commands::m->abort;
}

=head2 RedirectBoostedRequest

For an htmx boosted request, redirect it to current URL to make it behave like a normal request.

This is especially useful for download links, where boosted requests don't work.

=cut

sub RedirectBoostedRequest {
    if ( RequestENV('HTTP_HX_BOOSTED') ) {
        $HTML::Mason::Commands::r->headers_out->{'HX-Redirect'} = RequestENV('REQUEST_URI');
        $HTML::Mason::Commands::m->abort;
    }
}

=head2 GetStaticHeaders

return an arrayref of Headers (currently, Cache-Control and Expires).

=cut

sub GetStaticHeaders {
    my %args = @_;

    my $Visibility = 'private';
    if ( ! defined $args{Time} ) {
        $args{Time} = 0;
    } elsif ( $args{Time} eq 'no-cache' ) {
        $args{Time} = 0;
    } elsif ( $args{Time} eq 'forever' ) {
        $args{Time} = 30 * 24 * 60 * 60;
        $Visibility = 'public';
    }

    my $CacheControl = $args{Time}
        ? sprintf "max-age=%d, %s", $args{Time}, $Visibility
        : 'no-cache'
    ;

    my $expires = RT::Date->new(RT->SystemUser);
    $expires->SetToNow;
    $expires->AddSeconds( $args{Time} ) if $args{Time};

    return [
        Expires => $expires->RFC2616,
        'Cache-Control' => $CacheControl,
    ];
}

=head2 CacheControlExpiresHeaders

set both Cache-Control and Expires http headers

=cut

sub CacheControlExpiresHeaders {
    Plack::Util::header_iter( GetStaticHeaders(@_), sub {
        my ( $key, $val ) = @_;
        $HTML::Mason::Commands::r->headers_out->{$key} = $val;
    } );
}

=head2 StaticFileHeaders 

Send the browser a few headers to try to get it to (somewhat aggressively)
cache RT's static JavaScript and CSS files.

This routine could really use _accurate_ heuristics. (XXX TODO)

=cut

sub StaticFileHeaders {
    # remove any cookie headers -- if it is cached publicly, it
    # shouldn't include anyone's cookie!
    delete $HTML::Mason::Commands::r->err_headers_out->{'Set-Cookie'};

    # Expire things in a month.
    CacheControlExpiresHeaders( Time => 'forever' );
}

=head2 ComponentPathIsSafe PATH

Takes C<PATH> and returns a boolean indicating that the user-specified partial
component path is safe.

Currently "safe" means that the path does not start with a dot (C<.>), does
not contain a slash-dot C</.>, and does not contain any nulls.

=cut

sub ComponentPathIsSafe {
    my $self = shift;
    my $path = shift;
    return($path !~ m{(?:^|/)\.} and $path !~ m{\0});
}

=head2 LinkPathIsSafe PATH

Takes C<PATH>, a link target handed to a component to build its links from,
and returns a boolean indicating whether it is an internal path that is safe
to render into an C<href> or C<src> attribute.

Safe means the path is internal: it carries no URI scheme, is not protocol
relative, and holds nothing that could end the attribute it lands in. An
undefined or empty path is safe, since components give those their own
meaning.

Components that take such a path from their arguments must run it through
this and discard whatever fails.

=cut

sub LinkPathIsSafe {
    my $self = shift;
    my $path = shift;

    return 1 unless defined $path and length $path;

    # A scheme of any kind makes this someone else's URL rather than ours
    return 0 if $path =~ m{^[a-z][a-z0-9.+-]*:}i;

    # Protocol relative, including the backslash form browsers accept
    return 0 if $path =~ m{^[/\\]{2}};

    # Anything that could end the attribute we land in, and anything a
    # browser might strip before it looks for a scheme
    return 0 if $path =~ m{['"<>\s]|[^[:print:]]};

    return 1;
}

=head2 PathIsSafe

Takes a C<< Path => path >> and returns a boolean indicating that
the path is safely within RT's control or not. The path I<must> be
relative.

This function does not consult the filesystem at all; it is merely
a logical sanity checking of the path. This explicitly does not handle
symlinks; if you have symlinks in RT's webroot pointing outside of it,
then we assume you know what you are doing.

=cut

sub PathIsSafe {
    my $self = shift;
    my %args = @_;
    my $path = $args{Path};

    # Get File::Spec to clean up extra /s, ./, etc
    my $cleaned_up = File::Spec->canonpath($path);

    if (!defined($cleaned_up)) {
        $RT::Logger->info("Rejecting path that canonpath doesn't understand: $path");
        return 0;
    }

    # Forbid too many ..s. We can't just sum then check because
    # "../foo/bar/baz" should be illegal even though it has more
    # downdirs than updirs. So as soon as we get a negative score
    # (which means "breaking out" of the top level) we reject the path.

    my @components = split '/', $cleaned_up;
    my $score = 0;
    for my $component (@components) {
        if ($component eq '..') {
            $score--;
            if ($score < 0) {
                $RT::Logger->info("Rejecting unsafe path: $path");
                return 0;
            }
        }
        elsif ($component eq '.' || $component eq '') {
            # these two have no effect on $score
        }
        else {
            $score++;
        }
    }

    return 1;
}

=head2 SendStaticFile 

Takes a File => path and a Type => Content-type

If Type isn't provided and File is an image, it will
figure out a sane Content-type, otherwise it will
send application/octet-stream

Will set caching headers using StaticFileHeaders

=cut

sub SendStaticFile {
    my $self = shift;
    my %args = @_;
    my $file = $args{File};
    my $type = $args{Type};
    my $relfile = $args{RelativeFile};

    if (defined($relfile) && !$self->PathIsSafe(Path => $relfile)) {
        $HTML::Mason::Commands::r->status(400);
        $HTML::Mason::Commands::m->abort;
    }

    $self->StaticFileHeaders();

    unless ($type) {
        if ( $file =~ /\.(gif|png|jpe?g)$/i ) {
            $type = "image/$1";
            $type =~ s/jpg/jpeg/gi;
        }
        $type ||= "application/octet-stream";
    }
    $HTML::Mason::Commands::r->content_type($type);
    open( my $fh, '<', $file ) or die "couldn't open file: $!";
    binmode($fh);
    {
        local $/ = \16384;
        $HTML::Mason::Commands::m->out($_) while (<$fh>);
        $HTML::Mason::Commands::m->flush_buffer;
    }
    close $fh;
}



sub MobileClient {
    my $self = shift;

    return undef unless RT->Config->Get('ShowMobileSite');

if ((RequestENV('HTTP_USER_AGENT') || '') =~ /(?:hiptop|Blazer|Novarra|Vagabond|SonyEricsson|Symbian|NetFront|UP.Browser|UP.Link|Windows CE|MIDP|J2ME|DoCoMo|J-PHONE|PalmOS|PalmSource|iPhone|iPod|AvantGo|Nokia|Android|WebOS|S60|Mobile)/io && !$HTML::Mason::Commands::session{'NotMobile'})  {
    return 1;
} else {
    return undef;
}

}

=head2 ModernClient

This method identifies popular Perl http clients including L<LWP::UserAgent>
and L<WWW::Mechanize> for cases where we need to separate them from
other ordinary browsers that have JavaScript support.

Returns false if the user agent is empty or a L<LWP::UserAgent>/L<WWW::Mechanize>
client is detected, true otherwise.

This is mainly for classic RT tests that do not support lazy load.

This method does not identify end-user browsers based on feature support.
For example, it does not try to identify IE.

=cut

sub ModernClient {
    my $agent = RequestENV('HTTP_USER_AGENT') or return 0;
    return $agent =~ /libwww-perl|WWW-Mechanize/ ? 0 : 1;
}

sub StripContent {
    my %args    = @_;
    my $content = $args{Content};
    return '' unless $content;

    # Make the content have no 'weird' newlines in it
    $content =~ s/\r+\n/\n/g;

    my $return_content = $content;

    my $html = $args{ContentType} && $args{ContentType} eq "text/html";
    my $sigonly = $args{StripSignature};

    # massage content to easily detect if there's any real content
    $content =~ s/\s+//g; # yes! remove all the spaces
    if ( $html ) {
        # Remove the blank line added for signatures
        $content =~ s!<p>&nbsp;</p>!!g;
        # remove html version of spaces and newlines
        $content =~ s!&nbsp;!!g;
        $content =~ s!<br/?>!!g;
    }

    # Filter empty content when type is text/html
    return '' if $html && $content !~ /\S/;

    # If we aren't supposed to strip the sig, just bail now.
    return $return_content unless $sigonly;

    # Find the signature
    my $sig = $args{'CurrentUser'}->UserObj->Signature || '';
    $sig =~ s/\s+//g;

    # Check for plaintext sig
    return '' if not $html and $content =~ /^(--)?\Q$sig\E$/;

    # Check for html-formatted sig; we don't use EscapeHTML here
    # because we want to precisely match the escapting that FCKEditor
    # uses.

    if ($sig =~ /<.{1,5}>/) {
        # HTML sig
        $sig =~ s!&nbsp;!!g;
        $sig =~ s!<br/?>!!g;
        return ''
            if $html
            and $content =~ m{^(?:<p>)?(--)(?:<\/p>)?\Q$sig\E(?:</p>)?$};
    } else {
        # Backwards compatibility for old plaintext sigs in html content
        $sig =~ s/&/&amp;/g;
        $sig =~ s/</&lt;/g;
        $sig =~ s/>/&gt;/g;
        $sig =~ s/"/&quot;/g;
        $sig =~ s/'/&#39;/g;
        return '' if $html and $content =~ m{^(?:<p>)?(--)?\Q$sig\E(?:</p>)?$};
    }

    # Pass it through
    return $return_content;
}

sub DecodeARGS {
    my $ARGS = shift;

    # Later in the code we use
    # $m->comp( { base_comp => $m->request_comp }, $m->fetch_next, %ARGS );
    # instead of $m->call_next to avoid problems with UTF8 keys in
    # arguments.  Specifically, the call_next method pass through
    # original arguments, which are still the encoded bytes, not
    # characters.  "{ base_comp => $m->request_comp }" is copied from
    # mason's source to get the same results as we get from call_next
    # method; this feature is not documented.
    %{$ARGS} = map {

        # if they've passed multiple values, they'll be an array. if they've
        # passed just one, a scalar whatever they are, mark them as utf8
        my $type = ref($_);
        ( !$type )
            ? Encode::decode( 'UTF-8', $_, Encode::FB_PERLQQ )
            : ( $type eq 'ARRAY' )
            ? [ map { ref($_) ? $_ : Encode::decode( 'UTF-8', $_, Encode::FB_PERLQQ ) } @$_ ]
            : ( $type eq 'HASH' )
            ? { map { ref($_) ? $_ : Encode::decode( 'UTF-8', $_, Encode::FB_PERLQQ ) } %$_ }
            : $_
    } %$ARGS;
}

sub PreprocessTimeUpdates {
    my $ARGS = shift;

    my @msg;

    # This code validates and canonicalizes time inputs(including hours into minutes)
    foreach my $field ( keys %$ARGS ) {
        next unless $field =~ /^(.*)-TimeUnits$/i && $ARGS->{$1};
        my $local = $1;
        $ARGS->{$local} =~ s{\b (?: (\d+) \s+ )? (\d+)/(\d+) \b}
                      {($1 || 0) + $3 ? $2 / $3 : 0}xe;

        $ARGS->{$local} =~ s!^\s+!!;
        $ARGS->{$local} =~ s!\s+$!!;
        $ARGS->{$local} =~ s!,!!g;

        if ( $ARGS->{$local} && $ARGS->{$local} !~ /^$RE{num}{real}$/ ) {
            push @msg, HTML::Mason::Commands::loc( 'Invalid [_1]: it should be a number', HTML::Mason::Commands::loc( $local ) );
            next;
        }
        if ( $ARGS->{$field} && $ARGS->{$field} =~ /hours/i ) {
            $ARGS->{$local} *= 60;
        }

        # keep decimal part as the column in db is int
        $ARGS->{$local} = sprintf( '%.0f', $ARGS->{$local} );

        delete $ARGS->{$field};
    }

    return 1 unless @msg;
    return wantarray ? ( 0, @msg ) : 0;
}

sub MaybeEnableSQLStatementLog {

    my $log_sql_statements = RT->Config->Get('StatementLog');

    if ($log_sql_statements) {
        $RT::Handle->ClearSQLStatementLog;
        $RT::Handle->LogSQLStatements(1);
    }

}

my $role_cache_time = Time::HiRes::time();
sub MaybeRebuildCustomRolesCache {
    my $needs_update = RT->System->CustomRoleCacheNeedsUpdate;
    if ($needs_update > $role_cache_time) {
        RT::CustomRoles->RegisterRoles;
        $role_cache_time = $needs_update;
    }
}

sub LogRecordedSQLStatements {
    my %args = @_;

    my $log_sql_statements = RT->Config->Get('StatementLog');

    return unless ($log_sql_statements);

    my @log = $RT::Handle->SQLStatementLog;
    $RT::Handle->ClearSQLStatementLog;

    $RT::Handle->AddRequestToHistory({
        %{ $args{RequestData} },
        Queries => \@log,
    }) if $args{RequestData};

    my $current_user = $args{CurrentUser} || $HTML::Mason::Commands::session{'CurrentUser'};
    my $current_user_name = $current_user ? $current_user->Name : '';
    for my $stmt (@log) {
        my ( $time, $sql, $bind, $duration ) = @{$stmt};
        my @bind;
        if ( ref $bind ) {
            @bind = @{$bind};
        } else {

            # Older DBIx-SB
            $duration = $bind;
        }
        $RT::Logger->log(
            level   => $log_sql_statements,
            message => $current_user_name
                . " - "
                . "SQL("
                . sprintf( "%.6f", $duration )
                . "s): $sql;"
                . ( @bind ? "  [ bound values: @{[map{ defined $_ ? qq|'$_'| : 'undef'} @bind]} ]" : "" )
        );
    }

}

my $_has_validated_web_config = 0;
sub ValidateWebConfig {
    my $self = shift;

    # do this once per server instance, not once per request
    return if $_has_validated_web_config;
    $_has_validated_web_config = 1;

    my $port = RequestENV('SERVER_PORT');
    my $host = RequestENV('HTTP_X_FORWARDED_HOST') || RequestENV('HTTP_X_FORWARDED_SERVER')
            || RequestENV('HTTP_HOST')             || RequestENV('SERVER_NAME');
    ($host, $port) = ($1, $2) if $host =~ /^(.*?):(\d+)$/;

    if ( $port != RT->Config->Get('WebPort') and not RequestENV('rt.explicit_port')) {
        $RT::Logger->warn("The requested port ($port) does NOT match the configured WebPort ($RT::WebPort).  "
                         ."Perhaps you should Set(\$WebPort, $port); in RT_SiteConfig.pm, "
                         ."otherwise your internal hyperlinks may be broken.");
    }

    if ( $host ne RT->Config->Get('WebDomain') ) {
        $RT::Logger->warn("The requested host ($host) does NOT match the configured WebDomain ($RT::WebDomain).  "
                         ."Perhaps you should Set(\$WebDomain, '$host'); in RT_SiteConfig.pm, "
                         ."otherwise your internal hyperlinks may be broken.");
    }

    # Unfortunately, there is no reliable way to get the _path_ that was
    # requested at the proxy level; simply disable this warning if we're
    # proxied and there's a mismatch.
    my $proxied = RequestENV('HTTP_X_FORWARDED_HOST') || RequestENV('HTTP_X_FORWARDED_SERVER');
    if (RequestENV('SCRIPT_NAME') ne RT->Config->Get('WebPath') and not $proxied) {
        $RT::Logger->warn("The requested path ('" . RequestENV('SCRIPT_NAME') . "') does NOT match the configured WebPath ($RT::WebPath).  "
                         ."Perhaps you should Set(\$WebPath, '" .  RequestENV('SCRIPT_NAME') . "' in RT_SiteConfig.pm, "
                         ."otherwise your internal hyperlinks may be broken.");
    }
}

sub ComponentRoots {
    my $self = shift;
    my %args = ( Names => 0, @_ );
    my @roots;
    if (defined $HTML::Mason::Commands::m) {
        @roots = $HTML::Mason::Commands::m->interp->comp_root_array;
    } else {
        @roots = (
            [ local    => $RT::MasonLocalComponentRoot ],
            (map {[ "plugin-".$_->Name =>  $_->ComponentRoot ]} @{RT->Plugins}),
            [ standard => $RT::MasonComponentRoot ]
        );
    }
    @roots = map { $_->[1] } @roots unless $args{Names};
    return @roots;
}

sub StaticRoots {
    my $self   = shift;
    my @static = (
        $RT::LocalStaticPath,
        (map { $_->StaticDir } @{RT->Plugins}),
        $RT::StaticPath,
    );
    return grep { $_ and -d $_ } @static;
}

=head2 Themes

Returns the names of the themes this instance of RT provides, i.e. the
directories with a F<main.css> under F<css> in any of the L</StaticRoots>.
C<$WebDefaultStylesheet> and the per-user theme preference name one of these.

The list is cached for the life of the process, so a theme added on disk is
not offered until RT is restarted.

=cut

sub Themes {
    my $self = shift;

    state @themes;
    return @themes if @themes;

    my %seen;
    for my $root ( $self->StaticRoots ) {
        my $path = "$root/css";
        next unless -d $path;

        if ( opendir my $dh, $path ) {
            push @themes, grep { !/^\./ && -e "$path/$_/main.css" && !$seen{$_}++ } readdir $dh;
            closedir $dh;
        }
        else {
            RT->Logger->error("Can't read $path: $!");
        }
    }
    @themes = sort { lc $a cmp lc $b } @themes;
    return @themes;
}

our %IS_WHITELISTED_COMPONENT = (
    # The RSS feed embeds an auth token in the path, but query
    # information for the search.  Because it's a straight-up read, in
    # addition to embedding its own auth, it's fine.
    '/NoAuth/rss/dhandler' => 1,

    # While these can be used for denial-of-service against RT
    # (construct a very inefficient query and trick lots of users into
    # running them against RT) it's incredibly useful to be able to link
    # to a search result or bookmark a result page.
    '/Search/Results.html' => 1,
    '/Search/Simple.html'  => 1,
    '/m/tickets/search'    => 1,
    '/User/Search.html'    => 1,

    # This page takes Attachment and Transaction argument to figure
    # out what to show, but it's read only and will deny information if you
    # don't have ShowOutgoingEmail.
    '/Ticket/ShowEmailRecord.html' => 1,
);

our @WHITELISTED_RESULT_PAGES = (
    '/Search/Results.html',
);

# Whitelist arguments that do not indicate an effectful request.
our @GLOBAL_WHITELISTED_ARGS = (
    # For example, "id" is acceptable because that is how RT retrieves a
    # record.
    'id',

    # If they have a results= from MaybeRedirectForResults, that's also fine.
    'results',

    # The NotMobile flag is fine for any page; it's only used to toggle a flag
    # in the session related to which interface you get.
    'NotMobile',

    # The Shortener code
    'sc',

    # Pagination, which only says which page of results to show
    'Page',

    # Search and chart arguments, which only say what to show and how
    @SHORTENER_ARGS,
);

our %WHITELISTED_COMPONENT_ARGS = (
    # NewQuery - This is simply to clear the search query
    '/Search/Build.html' => ['NewQuery'],
    # Happens if you try and reply to a message in the ticket history or click a number
    # of options on a tickets Action menu
    '/Ticket/Update.html' => ['QuoteTransaction', 'Action', 'DefaultStatus'],
    # Action->Extract Article on a ticket's menu
    '/Articles/Article/ExtractIntoClass.html' => ['Ticket'],
    # Only affects display
    '/Ticket/Display.html' => ['HideUnsetFields'],

    '/Admin/Tools/RightsInspector.html' => ['Principal', 'Object', 'Right'],
    '/Helpers/RightsInspector/Search' => ['principal', 'object', 'right', 'continueAfter'],
);

# Components which are blacklisted from automatic, argument-based whitelisting.
# These pages are not idempotent when called with just an id.
our %IS_BLACKLISTED_COMPONENT = (
    # Takes only id and toggles bookmark state
    '/Helpers/Toggle/TicketBookmark' => 1,

    # Takes only id and revokes the named right
    '/Helpers/RightsInspector/Revoke' => 1,
);

sub IsCompCSRFWhitelisted {
    my $comp = shift;
    my $ARGS = shift;

    return 1 if $IS_WHITELISTED_COMPONENT{$comp} || $comp =~ m{^(?:/SelfService)?/Views/};

    my %args = %{ $ARGS };

    # If the user specifies a *correct* user and pass then they are
    # golden.  This acts on the presumption that external forms may
    # hardcode a username and password -- if a malicious attacker knew
    # both already, CSRF is the least of your problems.
    my $AllowLoginCSRF = not RT->Config->Get('RestrictLoginReferrer');
    if ($AllowLoginCSRF and defined($args{user}) and defined($args{pass})) {
        my $user_obj = RT::CurrentUser->new();
        $user_obj->Load($args{user});
        return 1 if $user_obj->id && $user_obj->IsPassword($args{pass});

        delete $args{user};
        delete $args{pass};
    }

    # Some pages aren't idempotent even with safe args like id; blacklist
    # them from the automatic whitelisting below.
    return 0 if $IS_BLACKLISTED_COMPONENT{$comp};

    if ( my %csrf_config = RT->Config->Get('ReferrerComponents') ) {
        if (exists $csrf_config{$comp}) {
            my $value = $csrf_config{$comp};
            if ( ref $value eq 'ARRAY' ) {
                delete $args{$_} for @$value;
                return %args ? 0 : 1;
            }
            else {
                return $value ? 1 : 0;
            }
        }
    }

    return AreCompCSRFParametersWhitelisted($comp, \%args);
}

sub AreCompCSRFParametersWhitelisted {
    my $sub = shift;
    my $ARGS = shift;

    my %leftover_args = %{ $ARGS };

    # Join global whitelist and component-specific whitelist
    my @whitelisted_args = (@GLOBAL_WHITELISTED_ARGS, @{ $WHITELISTED_COMPONENT_ARGS{$sub} || [] });

    for my $arg (@whitelisted_args) {
        delete $leftover_args{$arg};
    }

    # If there are no arguments, then it's likely to be an idempotent
    # request, which are not susceptible to CSRF
    return !%leftover_args;
}

sub IsRefererCSRFWhitelisted {
    my $referer = _NormalizeHost(shift);
    my $base_url = _NormalizeHost(RT->Config->Get('WebBaseURL'));
    $base_url = $base_url->host_port;

    # For URIs without host_port (e.g., android-app://), use authority
    my $referer_key = $referer->can('host_port') ? $referer->host_port : $referer->authority;

    my $configs;
    for my $config ( $base_url, RT->Config->Get('ReferrerWhitelist') ) {
        push @$configs, $config;

        # Handle full URIs in whitelist (e.g., android-app://com.slack/)
        if ( $config =~ m{://} ) {
            my $config_uri = URI->new($config);
            # Scheme must match for URI configs
            next unless $referer->scheme eq $config_uri->scheme;
            $config = $config_uri->can('host_port') ? $config_uri->host_port : $config_uri->authority;
        }

        if ($config eq '*') {
            # Bare wildcard matches anything (but scheme already matched above)
            return 1;
        }
        elsif ($config =~ /\*/) {
            # Turn a literal * into a domain component or partial component match.
            # Refer to http://tools.ietf.org/html/rfc2818#page-5
            my $regex = join "[a-zA-Z0-9\-]*",
                         map { quotemeta($_) }
                       split /\*/, $config;

            return 1 if $referer_key =~ /^$regex$/i;
        } else {
            return 1 if $referer_key eq $config;
        }
    }

    return (0,$referer,$configs);
}

=head3 IsLoginPageReferer

Returns true if the current request came from RT's login page.

A request qualifies if it supplies a Referrer header, and that Referrer is one of
the URLs where RT serves the login form, which is the login page itself, or the index
page, which renders the form inline for a logged-out user.

REST endpoints are exempt. Their clients are not browsers and send no
Referrer, and with C<$RestrictReferrer> enabled L</IsPossibleCSRF> confines a
session created by a REST request to REST endpoints, so such a session cannot
be used to browse RT.

=cut

sub IsLoginPageReferer {
    return 1 if $HTML::Mason::Commands::r->path_info =~ m{^/+REST/\d+\.\d+(/|$)};

    my $referer = RequestENV('HTTP_REFERER') or return 0;
    my $uri     = URI->new($referer);

    # A Referrer with no host and port is never a page RT served.
    # @ReferrerWhitelist can accept one anyway: android-app://com.slack/
    # matches on authority, and its path of / would read as the index page.
    return 0 unless $uri->can('host_port');

    # The login form is served by RT itself, so the Referrer has to be a host
    # RT answers to.
    my ($host_ok) = IsRefererCSRFWhitelisted($referer);
    return 0 unless $host_ok;

    my $path    = $uri->path // '';
    my $webpath = RT->Config->Get('WebPath') || '';
    return 0 unless $path =~ s{^\Q$webpath\E}{};
    $path = '/' unless length $path;

    return $path =~ m{^(?:/(?:index\.html)?|/m/?(?:index\.html)?|/NoAuth/Login\.html)$} ? 1 : 0;
}

=head3 _NormalizeHost

Takes a URI and creates a URI object that's been normalized
to handle common problems such as localhost vs 127.0.0.1

=cut

sub _NormalizeHost {

    my $uri= URI->new(shift);
    if ( $uri->can('host') ) {
        $uri->host('127.0.0.1') if $uri->host eq 'localhost';
    }

    return $uri;

}

sub IsPossibleCSRF {
    my $ARGS = shift;

    # If first request on this session is to a REST endpoint, then
    # whitelist the REST endpoints -- and explicitly deny non-REST
    # endpoints.  We do this because using a REST cookie in a browser
    # would open the user to CSRF attacks to the REST endpoints.
    my $path = $HTML::Mason::Commands::r->path_info;

    unless ( defined $HTML::Mason::Commands::session{'REST'} ) {
        RT::Interface::Web::Session::Set(
            Key   => 'REST',
            Value => scalar( $path =~ m{^/+REST/\d+\.\d+(/|$)} ),
        );
    }

    if ($HTML::Mason::Commands::session{'REST'}) {
        return 0 if $path =~ m{^/+REST/\d+\.\d+(/|$)};
        my $why = <<EOT;
This login session belongs to a REST client, and cannot be used to
access non-REST interfaces of RT for security reasons.
EOT
        my $details = <<EOT;
Please log out and back in to obtain a session for normal browsing.  If
you understand the security implications, disabling RT's CSRF protection
will remove this restriction.
EOT
        chomp $details;
        HTML::Mason::Commands::Abort( $why, Details => $details );
    }

    return 0 if IsCompCSRFWhitelisted(
        $HTML::Mason::Commands::m->request_comp->path,
        $ARGS
    );

    # if there is no Referer header then assume the worst
    return (1,
            "your browser did not supply a Referrer header", # loc
        ) if !RequestENV('HTTP_REFERER');

    my ($whitelisted, $browser, $configs) = IsRefererCSRFWhitelisted(RequestENV('HTTP_REFERER'));
    return 0 if $whitelisted;

    my $browser_key = $browser->can('host_port') ? $browser->host_port : $browser->as_string;

    if ( @$configs > 1 ) {
        return (1,
                "the Referrer header supplied by your browser ([_1]) is not allowed by RT's configured hostname ([_2]) or whitelisted hosts ([_3])", # loc
                $browser_key,
                shift @$configs,
                join(', ', @$configs) );
    }

    return (1,
            "the Referrer header supplied by your browser ([_1]) is not allowed by RT's configured hostname ([_2])", # loc
            $browser_key,
            $configs->[0]);
}

# CSRF tokens expire after this many seconds; they are meant to be used immediately
our $CSRF_TOKEN_TTL = 300;

sub ExpandCSRFToken {
    my $ARGS = shift;

    my $token = delete $ARGS->{CSRF_Token};
    return unless $token;

    my $data = $HTML::Mason::Commands::session{'CSRF'}{$token};
    return unless $data;
    return unless $data->{path} eq $HTML::Mason::Commands::r->path_info;

    # Reject expired tokens
    if ( time - ( $data->{created} // 0 ) > $CSRF_TOKEN_TTL ) {
        RT::Interface::Web::Session::Delete(
            Key    => 'CSRF',
            SubKey => $token,
        );
        return;
    }

    my $user = $HTML::Mason::Commands::session{'CurrentUser'}->UserObj;
    return unless $user->ValidateAuthString( $data->{auth}, $token );

    %{$ARGS} = %{$data->{args}};
    $HTML::Mason::Commands::DECODED_ARGS = $ARGS;

    # We explicitly stored file attachments with the request, but not in
    # the session yet, as that would itself be an attack.  Put them into
    # the session now, so they'll be visible.
    if ($data->{attach}) {
        my $filename = $data->{attach}{filename};
        my $mime     = $data->{attach}{mime};

        RT::Interface::Web::Session::Set(
            Key       => 'Attachments',
            SubKey    => $ARGS->{'Token'}||'',
            SubSubKey => $filename,
            Value     => $mime,
        );
    }

    RT::Interface::Web::Session::Delete(
        Key    => 'CSRF',
        SubKey => $token,
    );

    # Render main content directly, otherwise /Elements/Header would emit a deferred htmx GET
    # that would re-fetch the URL and lose the args we just restored from the session.
    $HTML::Mason::Commands::m->notes( 'LoadMainContent', 1 );
    return 1;
}

sub StoreRequestToken {
    my $ARGS = shift;

    my $now   = time;
    my $token = RT::Util::random_hex(32);
    unless ( defined $token ) {
        RT->Logger->error("Couldn't generate a request token");
        return;
    }

    my $user = $HTML::Mason::Commands::session{'CurrentUser'}->UserObj;
    my $auth = $user->GenerateAuthString( $token );
    unless ( defined $auth ) {
        RT->Logger->error("Couldn't sign a request token for user " . $user->id);
        return;
    }

    my $data = {
        auth    => $auth,
        path    => $HTML::Mason::Commands::r->path_info,
        args    => $ARGS,
        created => $now,
    };
    if ($ARGS->{Attach}) {
        my $attachment = HTML::Mason::Commands::MakeMIMEEntity( AttachmentFieldName => 'Attach' );
        my $file_path = delete $ARGS->{'Attach'};

        # This needs to be decoded because the value is a reference;
        # hence it was not decoded along with all of the standard
        # arguments in DecodeARGS
        $data->{attach} = {
            filename => Encode::decode("UTF-8", "$file_path"),
            mime     => $attachment,
        };
    }

    # Store the new token atomically; Set also refreshes the in-memory session
    # from storage, so subsequent reads reflect any concurrent updates.
    RT::Interface::Web::Session::Set(
        Key    => 'CSRF',
        SubKey => $token,
        Value  => $data,
    );

    # Purge expired tokens using individual deletes so each is atomic
    for my $item ( keys %{ $HTML::Mason::Commands::session{'CSRF'} } ) {
        my $created = $HTML::Mason::Commands::session{'CSRF'}{$item}{created} // 0;
        if ( $now - $created > $CSRF_TOKEN_TTL ) {
            RT::Interface::Web::Session::Delete(
                Key    => 'CSRF',
                SubKey => $item,
            );
        }
    }

    # Belt-and-suspenders cap in case of any unusual accumulation
    if ( keys %{ $HTML::Mason::Commands::session{'CSRF'} } > 10 ) {
        for my $item (
            sort {
                ( $HTML::Mason::Commands::session{'CSRF'}{$a}{created} // 0 )
                    <=> ( $HTML::Mason::Commands::session{'CSRF'}{$b}{created} // 0 )
            } keys %{ $HTML::Mason::Commands::session{'CSRF'} }
            )
        {
            RT::Interface::Web::Session::Delete(
                Key    => 'CSRF',
                SubKey => $item,
            );
            last if keys %{ $HTML::Mason::Commands::session{'CSRF'} } <= 10;
        }
    }

    return $token;
}

sub MaybeShowInterstitialCSRFPage {
    my $ARGS = shift;

    return unless RT->Config->Get('RestrictReferrer');

    if ( $HTML::Mason::Commands::session{CurrentUser}->Id
        && !( IsRefererCSRFWhitelisted( GetWebURLFromRequest() ) )[0] )
    {
        push @{ $HTML::Mason::Commands::m->notes('SystemWarnings') }, $HTML::Mason::Commands::session{CurrentUser}
            ->loc( 'Some features, including inline edit, do not work under the current domain. Please use the configured domain instead: [_1]', '<a href="' . RT->Config->Get('WebURL') . '">' . RT->Config->Get('WebURL') . '</a>' );
    }

    # Deal with the form token provided by the interstitial, which lets
    # browsers which never set referer headers still use RT, if
    # painfully.  This blows values into ARGS
    return if ExpandCSRFToken($ARGS);

    my ($is_csrf, $msg, @loc) = IsPossibleCSRF($ARGS);
    return if !$is_csrf;

    $RT::Logger->notice("Possible CSRF: ".RT::CurrentUser->new->loc($msg, @loc));

    if ( RequestENV('HTTP_HX_REQUEST') && !RequestENV('HTTP_HX_BOOSTED') ) {
        $HTML::Mason::Commands::r->headers_out->{'HX-Trigger'} = EncodeJSON(
            {
                CSRFDetected => $HTML::Mason::Commands::session{CurrentUser}->loc('Possible CSRF detected, please use official domain instead: [_1]', RT->Config->Get('WebURL') )
            },
            ascii => 1,
        );
    }

    my $token;
    my $original_url;
    # For widget requests like PreviewScrips, link to current page instead.
    if (   ( RequestENV('HTTP_X_REQUESTED_WITH') || '' ) eq 'XMLHttpRequest'
        || ( RequestENV('HTTP_HX_REQUEST') && !RequestENV('HTTP_HX_BOOSTED') ) )
    {
        my $uri          = URI->new( RequestENV('HTTP_HX_CURRENT_URL') || RequestENV('HTTP_REFERER') );
        my $official_uri = URI->new( RT->Config->Get('WebBaseURL') );
        $uri->scheme( $official_uri->scheme );
        $uri->host( $official_uri->host );
        $uri->port( $official_uri->port );
        $original_url = "$uri";
    }
    else {
        $original_url
            = RT->Config->Get('WebBaseURL') . RT->Config->Get('WebPath') . $HTML::Mason::Commands::r->path_info;
        $token = StoreRequestToken($ARGS);

        unless ( defined $token ) {
            # The interstitial is what lets the user confirm this request, and it
            # needs a token. Without one, refuse rather than wave the request
            # through the check the interstitial exists to perform.
            HTML::Mason::Commands::Abort(
                HTML::Mason::Commands::loc("Your request could not be verified. Please try again, and contact your administrator if the problem persists."),
                Code => HTTP::Status::HTTP_INTERNAL_SERVER_ERROR,
            );
        }
    }

    $HTML::Mason::Commands::m->comp(
        '/Elements/CSRF',
        OriginalURL => $original_url,
        Reason => HTML::Mason::Commands::loc( $msg, @loc ),
        Token => $token,
        FullPage => $token ? 1 : 0,
    );
    # Calls abort, never gets here
}

our @POTENTIAL_PAGE_ACTIONS = (
    qr'/Ticket/Create.html' => "create a ticket",              # loc
    qr'/Ticket/'            => "update a ticket",              # loc
    qr'/Admin/'             => "modify RT's configuration",    # loc
    qr'/Approval/'          => "update an approval",           # loc
    qr'/Articles/'          => "update an article",            # loc
    qr'/Dashboards/'        => "modify a dashboard",           # loc
    qr'/m/ticket/'          => "update a ticket",              # loc
    qr'Prefs'               => "modify your preferences",      # loc
    qr'/Search/'            => "modify or access a search",    # loc
    qr'/SelfService/Create' => "create a ticket",              # loc
    qr'/SelfService/'       => "update a ticket",              # loc
);

sub PotentialPageAction {
    my $page = shift;
    my @potentials = @POTENTIAL_PAGE_ACTIONS;
    while (my ($pattern, $result) = splice @potentials, 0, 2) {
        return HTML::Mason::Commands::loc($result)
            if $page =~ $pattern;
    }
    return "";
}

=head2 RewriteInlineImages PARAMHASH

Turns C<< <img src="cid:..."> >> elements in HTML into working images pointing
back to RT's stored copy.

Takes the following parameters:

=over 4

=item Content

Scalar ref of the HTML content to rewrite.  Modified in place to support the
most common use-case.

=item Attachment

The L<RT::Attachment> object from which the Content originates.

=item Related (optional)

Array ref of related L<RT::Attachment> objects to use for C<Content-ID> matching.

Defaults to the result of the C<Siblings> method on the passed Attachment.

=item AttachmentPath (optional)

The base path to use when rewriting C<src> attributes.

Defaults to C< $WebPath/Ticket/Attachment >

=back

In scalar context, returns the number of elements rewritten.

In list content, returns the attachments IDs referred to by the rewritten <img>
elements, in the order found.  There may be duplicates.

=cut

sub RewriteInlineImages {
    my %args = (
        Content         => undef,
        Attachment      => undef,
        Related         => undef,
        AttachmentPath  => RT->Config->Get('WebPath')."/Ticket/Attachment",
        @_
    );

    return unless defined $args{Content}
              and ref $args{Content} eq 'SCALAR'
              and defined $args{Attachment};

    my $related_part = $args{Attachment}->Closest("multipart/related")
        or return;

    $args{Related} ||= $related_part->Children->ItemsArrayRef;
    return unless @{$args{Related}};

    my $content = $args{'Content'};
    my @rewritten;

    require HTML::RewriteAttributes::Resources;
    $$content = HTML::RewriteAttributes::Resources->rewrite($$content, sub {
        my $cid  = shift;
        my %meta = @_;
        return $cid unless lc $meta{tag} eq 'img';

        if ( !$meta{attrs}{loading} ) {
            $meta{attrs}{loading} = 'lazy';
            push @{ $meta{attr_list} }, 'loading';
        }

        return $cid unless lc $meta{attr} eq 'src' && $cid =~ s/^cid://i;

        for my $attach (@{$args{Related}}) {
            if (($attach->GetHeader('Content-ID') || '') =~ /^(<)?\Q$cid\E(?(1)>)$/) {
                push @rewritten, $attach->Id;
                if ( $attach->SHA ) {
                    return "$args{AttachmentPath}/" . $attach->SHA;
                }
                else {
                    return "$args{AttachmentPath}/" . $attach->TransactionId . '/' . $attach->Id;
                }
            }
        }

        # No attachments means this is a bogus CID. Just pass it through.
        RT->Logger->debug(qq[Found bogus inline image src="cid:$cid"]);
        return "cid:$cid";
    });
    return @rewritten;
}

=head2 GetCustomFieldInputName(CustomField => $cf_object, Object => $object, Grouping => $grouping_name)

Returns the standard custom field input name; this is complementary to
L</_ParseObjectCustomFieldArgs>.  Takes the following arguments:

=over

=item CustomField => I<L<RT::CustomField> object>

Required.

=item Object => I<object>

The object that the custom field is applied to; optional.  If omitted,
defaults to a new object of the appropriate class for the custom field.

=item Grouping => I<CF grouping>

The grouping that the custom field is being rendered in.  Groupings
allow a custom field to appear in more than one location per form.

=back

=cut

sub GetCustomFieldInputName {
    my %args = (
        CustomField => undef,
        Object      => undef,
        Grouping    => undef,
        @_,
    );

    my $name = GetCustomFieldInputNamePrefix(%args);

    if ( $args{CustomField}->Type eq 'Select' ) {
        if ( $args{CustomField}->RenderType eq 'List' and $args{CustomField}->SingleValue ) {
            $name .= 'Value';
        }
        else {
            $name .= 'Values';
        }
    }
    elsif ( $args{CustomField}->Type =~ /^(?:Binary|Image)$/ ) {
        $name .= 'Upload';
    }
    elsif ( $args{CustomField}->Type =~ /^(?:Date|DateTime|Text|HTML|Wikitext)$/ ) {
        $name .= 'Values';
    }
    else {
        if ( $args{CustomField}->SingleValue ) {
            $name .= 'Value';
        }
        else {
            $name .= 'Values';
        }
    }

    return $name;
}

=head2 GetCustomFieldInputNamePrefix(CustomField => $cf_object, Object => $object, Grouping => $grouping_name)

Returns the standard custom field input name prefix(without "Value" or alike suffix)

=cut

sub GetCustomFieldInputNamePrefix {
    my %args = (
        CustomField => undef,
        Object      => undef,
        Grouping    => undef,
        @_,
    );

    # Strip non-word characters from grouping to ensure consistent input names
    $args{Grouping} =~ s/\W//g if $args{Grouping};

    my $prefix = join '-', 'Object', ref( $args{Object} ) || $args{CustomField}->ObjectTypeFromLookupType,
        ( $args{Object} && $args{Object}->id ? $args{Object}->id : '' ),
        'CustomField' . ( $args{Grouping} ? ":$args{Grouping}" : '' ),
        $args{CustomField}->id, '';

    return $prefix;
}

sub RequestENV {
    my $name = shift;

    my $value;
    # For fake requests like dashboard mailer, the cgi_object call might die.
    eval {
        my $env = $HTML::Mason::Commands::m->cgi_object->env;
        $value = $name ? $env->{$name} : $env;
    };

    return $value;
}

=head2 ExpandShortenerCode $ARGS

Expand shortener code and put expanded ones into C<$ARGS>.

=cut

sub ExpandShortenerCode {
    my $ARGS = shift;
    if ( my $sc = $ARGS->{sc} ) {
        my $shortener = RT::Shortener->new( $HTML::Mason::Commands::session{CurrentUser} );
        $shortener->LoadByCode($sc);
        if ( $shortener->Id ) {
            my $content = $shortener->DecodedContent;
            $shortener->_SetLastAccessed;

            if ( my $search_id = delete $content->{SavedSearchId} ) {
                my $search = RT::SavedSearch->new( $HTML::Mason::Commands::session{CurrentUser} );
                my ( $ret, $msg ) = $search->LoadById($search_id);
                if ($ret) {
                    my %search_content = %{ $search->Content || {} };
                    my $type           = $search->Type;
                    my $id             = $search_id;
                    if ( $type =~ /Chart/ ) {
                        $content->{SavedChartSearchId} = $id;
                    }
                    elsif ( $type eq 'Graph' ) {
                        $content->{SavedSearchId} = $id;
                        $content->{SearchType} = 'Graph';
                    }
                    else {
                        $content->{SavedSearchId} = $id;
                        $content->{Class}         = "RT::${type}s";
                    }

                    $content->{SearchFields}    = [ keys %search_content ];
                    $content->{SavedSearchLoad} = $content->{SavedSearchId} || $content->{SavedChartSearchId};
                }
                else {
                    RT->Logger->warning("Could not load saved search $sc: $msg");
                    push @{ $HTML::Mason::Commands::session{Actions}{''} },
                        HTML::Mason::Commands::loc( "Could not load saved search [_1]: [_2]", $sc, $msg );
                }
            }

            # Shredder uses different parameters from search pages
            if ( $HTML::Mason::Commands::r->path_info =~ m{^/+Admin/Tools/Shredder} ) {
                if ( $content->{Class} =~ /RT::(.+)/ ) {
                    my $plugin = $1;
                    unless ( exists $ARGS->{"$plugin:query"} ) {
                        if ( $plugin eq 'Transactions' ) {
                            $ARGS->{"$plugin:query"}
                                = HTML::Mason::Commands::PreprocessTransactionSearchQuery( Query => $content->{Query} );
                        }
                        else {
                            $ARGS->{"$plugin:query"} = $content->{Query};
                        }
                    }
                    $ARGS->{"$plugin:limit"} = $content->{RowsPerPage}
                        unless exists $ARGS->{"$plugin:limit"};
                }
            }
            else {
                for my $key ( keys %$content ) {

                    # Direct passed in arguments have higher priority, so
                    # people can easily create a new search based on an
                    # existing shortener.
                    if ( !exists $ARGS->{$key} ) {
                        $ARGS->{$key} = $content->{$key};
                    }
                }
            }
        }
        else {
            RT->Logger->warning("Could not find short URL code $sc");
            push @{ $HTML::Mason::Commands::session{Actions}{''} },
                HTML::Mason::Commands::loc( "Could not find short URL code [_1]", $sc );
            RT::Interface::Web::Session::Set(
                Key   => 'Actions',
                SubKey => '',
                Value => $HTML::Mason::Commands::session{Actions}{''},
            );
        }
    }
}

=head2 ExtractImages Content => $Content, CurrentUser => $CurrentUser

Extract images from $HTML and convert them to src="cid:..."

Currently it supports images embedded in base64 and ones linking to existing
ticket attachments.

Returns the modified HTML and extracted images, each image is a hashref
containing:

    cid: content id
    content_type: image type
    content: image data

=cut

sub ExtractImages {
    my %args = (
        Content     => undef,
        CurrentUser => $HTML::Mason::Commands::session{CurrentUser},
        @_,
    );

    my $content = $args{Content};
    my ( @images, %added );
    require HTML::RewriteAttributes::Resources;
    $content = HTML::RewriteAttributes::Resources->rewrite(
        $content,
        sub {
            my $uri  = shift;
            my %meta = @_;
            return $uri unless lc $meta{tag} eq 'img' && lc $meta{attr} eq 'src';

            my ( $content_type, $content );
            if ( $uri =~ m{^data:(.+);base64,(.+)}s ) {
                $content_type = $1;
                $content      = decode_base64($2);
            }
            elsif ( $uri =~ m{^/(?:SelfService|Ticket)/Attachment/(?:\d+/(\d+)|(\w{64})$)} ) {
                my ( $id, $sha ) = ( $1, $2 );
                my $attachment = RT::Attachment->new( $args{CurrentUser} );
                if ($id) {
                    $attachment->Load($id);
                }
                else {
                    my $attachments = RT::Attachments->new( $args{CurrentUser} );
                    $attachments->Columns('id');
                    $attachments->Limit( FIELD => 'SHA', VALUE => $sha );

                    if ( my $count = $attachments->Count ) {
                        # Add pagination in case there are too many matched records.
                        my $pages = int( $count / 1000 );
                        $attachments->RowsPerPage(1000);
                        my $page = 0;
                        while ( $page <= $pages ) {
                            $attachments->GotoPage($page);
                            if ( my $first = $attachments->First ) {
                                $attachment->Load( $first->Id );
                                last;
                            }
                            $page++;
                        }
                    }
                }

                if ( !$attachment->Id ) {
                    RT->Logger->warning( "Attachment " . ( $id ? "#$id" : $sha ) . " could not be loaded" );
                }
                elsif ( $attachment->CurrentUserCanSee ) {
                    $content_type = $attachment->ContentType;
                    $content      = $attachment->Content;
                }
                else {
                    RT->Logger->warning( "Attachment #"
                            . $attachment->Id
                            . " is not visible to current user #"
                            . $args{CurrentUser}->Id );
                }
            }

            if ($content) {
                my $cid = sha1_hex($content) . '@' . RT->Config->Get('rtname');
                push @images, { cid => $cid, content => $content, content_type => $content_type } unless $added{$cid}++;
                return "cid:$cid";
            }

            return $uri;
        }
    );
    return ( $content, @images );
}

=head2 ProcessExistingPasswordChangeRequest ARGSRef

Shared handler for the privileged and unprivileged existing-password
compliance-change pages. Loads the current user via C<RT::SystemUser>
(the admin has opted into enforcement, so the page bypasses the usual
C<ModifySelf> requirement). Silently redirects to C<WebURL> when the
session marker is absent, regardless of request method.

On a POST with C<Password>/C<PasswordConfirm>, checks C<CurrentPassword>,
validates the new password against the policy, sets it on success, clears
the marker, and redirects to C<ExistingPasswordPolicyChangeNext> (or
C<WebURL>).
Validation failures are returned to the caller for display.

Returns C<($user, \@results, \@policy_requirements)>.

=cut

sub ProcessExistingPasswordChangeRequest {
    my $ARGSRef = shift;

    my $user = RT::User->new( RT->SystemUser );
    $user->Load( $HTML::Mason::Commands::session{CurrentUser}->Id );

    # Policy messages are localized for the object's current user
    my $self_user = $HTML::Mason::Commands::session{CurrentUser}->UserObj;

    unless ( $HTML::Mason::Commands::session{ExistingPasswordPolicyViolation} ) {
        Redirect( RT->Config->Get('WebURL') );
    }

    my @results;

    if ( RequestENV('REQUEST_METHOD') eq 'POST' && ( $ARGSRef->{Password} || $ARGSRef->{PasswordConfirm} ) ) {
        if ( !$user->IsPassword( $ARGSRef->{CurrentPassword} // '' ) ) {
            push @results, HTML::Mason::Commands::loc('Please enter your current password correctly.');
        }
        elsif ( ( $ARGSRef->{Password} // '' ) ne ( $ARGSRef->{PasswordConfirm} // '' ) ) {
            push @results, HTML::Mason::Commands::loc("The two passwords you typed didn't match.");
        }
        else {
            my ( $ok, $msg ) = $self_user->ValidatePassword( $ARGSRef->{Password} );
            if ( !$ok ) {
                push @results, $msg;
            }
            else {
                ( $ok, $msg ) = $user->SetPassword( $ARGSRef->{Password} );
                if ($ok) {
                    my $next = $HTML::Mason::Commands::session{ExistingPasswordPolicyChangeNext}
                        || RT->Config->Get('WebURL');
                    RT::Interface::Web::Session::Delete( Key => $_ )
                        for qw/ExistingPasswordPolicyViolation ExistingPasswordPolicyChangeNext/;
                    Redirect($next);
                }
                else {
                    push @results, $msg;
                }
            }
        }
    }

    my @policy_requirements = $self_user->PasswordPolicyRequirements;
    return ( $user, \@results, \@policy_requirements );
}

package HTML::Mason::Commands;

use vars qw/$r $m %session/;

use Scalar::Util qw(blessed);

sub Menu {
    return $HTML::Mason::Commands::m->notes('menu');
}

sub SearchResultsPageMenu {
    return $HTML::Mason::Commands::m->notes('search-results-page-menu');
}

sub PageMenu {
    return $HTML::Mason::Commands::m->notes('page-menu');
}

sub PageWidgets {
    return $HTML::Mason::Commands::m->notes('page-widgets');
}

sub RenderMenu {
    my %args = (toplevel => 1, parent_id => '', depth => 0, @_);
    return unless $args{'menu'};

    my ($menu, $depth, $toplevel, $id, $parent_id)
        = @args{qw(menu depth toplevel id parent_id)};

    my $interp = $m->interp;
    my $web_path = RT->Config->Get('WebPath');

    my $res = '';
    $res .= ' ' x $depth;
    $res .= '<ul';
    $res .= ' id="'. $interp->apply_escapes($id, 'h') .'"'
        if $id;
    my $class = $args{class} // '';
    $class .= $toplevel ? ' navbar-nav toplevel' : ' dropdown-menu';
    $res .= " class='$class'";
    $res .= ">\n";

    for my $child ($menu->children) {
        $res .= ' 'x ($depth+1);

        my $item_id = lc(($parent_id? "$parent_id-" : "") .$child->key);
        $item_id =~ s/\s/-/g;
        my $eitem_id = $interp->apply_escapes($item_id, 'h');
        $res .= qq{<li id="li-$eitem_id"};

        my @classes;
        push @classes, 'nav-item dropdown' if $toplevel;
        push @classes, 'has-children' if $child->has_children;
        push @classes, 'dropend' if !$toplevel && $child->has_children;
        $res .= ' class="'. join( ' ', @classes ) .'"'
            if @classes;

        $res .= '>';

        if ( my $tmp = $child->raw_html ) {
            $res .= $tmp;
        } else {
            $res .= qq{<a id="$eitem_id" class="menu-item rounded };
            $res .= 'active ' if $child->active;
            if ( $toplevel ) {
                $res .= $child->has_children ? 'nav-link dropdown-toggle' : 'nav-link';
            }
            else {
                $res .= $child->has_children ? 'dropdown-item dropdown-toggle' : 'dropdown-item';
            }
            if ( $tmp = $child->class ) {
                $res .= ' '. $interp->apply_escapes($tmp, 'h');
            }
            $res .= ' btn' if ( defined $id && ( $id eq 'page-menu' || $id eq 'search-results-page-menu' ) );
            $res .= '"';

            my $path = $child->path;
            my $url = (not $path or $path =~ m{^\w+:/}) ? $path : $web_path . $path;
            $url ||= "#";
            $res .= ' href="'. $interp->apply_escapes($url, 'h') .'"';

            if ( $tmp = $child->target ) {
                $res .= ' target="'. $interp->apply_escapes($tmp, 'h') .'"'
            }

            if ($child->attributes) {
                for my $key (keys %{$child->attributes}) {
                    my ($name, $value) = map { $interp->apply_escapes($_, 'h') }
                                             $key, $child->attributes->{$key};
                    $res .= " $name=\"$value\"";
                }
            }
            $res .= '>';

            if ( $child->escape_title ) {
                $res .= $interp->apply_escapes($child->title, 'h');
            } else {
                $res .= $child->title;
            }
            $res .= '</a>';
        }

        if ( $child->has_children ) {
            $res .= "\n";
            $res .= RenderMenu(
                menu => $child,
                toplevel => 0,
                parent_id => $item_id,
                depth => $depth+1,
                return => 1,
            );
            $res .= "\n";
            $res .= ' ' x ($depth+1);
        }
        $res .= "</li>\n";
    }
    $res .= ' ' x $depth;
    $res .= '</ul>';
    return $res if $args{'return'};

    $m->print($res);
    return '';
}

=head2 loc ARRAY

loc is a nice clean global routine which calls $session{'CurrentUser'}->loc()
with whatever it's called with. If there is no $session{'CurrentUser'}, 
it creates a temporary user, so we have something to get a localisation handle
through

=cut

sub loc {

    if ( $session{'CurrentUser'}
        && UNIVERSAL::can( $session{'CurrentUser'}, 'loc' ) )
    {
        return ( $session{'CurrentUser'}->loc(@_) );
    } elsif (
        my $u = eval {
            RT::CurrentUser->new();
        }
        )
    {
        return ( $u->loc(@_) );
    } else {

        # pathetic case -- SystemUser is gone.
        return $_[0];
    }
}



=head2 loc_fuzzy STRING

loc_fuzzy is for handling localizations of messages that may already
contain interpolated variables, typically returned from libraries
outside RT's control.  It takes the message string and extracts the
variable array automatically by matching against the candidate entries
inside the lexicon file.

=cut

sub loc_fuzzy {
    my $msg = shift;

    if ( $session{'CurrentUser'}
        && UNIVERSAL::can( $session{'CurrentUser'}, 'loc' ) )
    {
        return ( $session{'CurrentUser'}->loc_fuzzy($msg) );
    } else {
        my $u = RT::CurrentUser->new( RT->SystemUser->Id );
        return ( $u->loc_fuzzy($msg) );
    }
}


# Error - calls Error and aborts
sub Abort {
    my $why  = shift;
    my %args = @_;

    $args{Code} //= HTTP::Status::HTTP_OK;

    $r->headers_out->{'Status'} = $args{Code} . ' ' . HTTP::Status::status_message($args{Code});

    if (   $session{'ErrorDocument'}
        && $session{'ErrorDocumentType'} )
    {
        $r->content_type( $session{'ErrorDocumentType'} );
        $m->comp( $session{'ErrorDocument'}, Why => $why, %args );
        $m->abort;
    } else {
        $m->comp( "/Elements/Error", Why => $why, %args );
        $m->abort;
    }
}

sub MaybeRedirectForResults {
    my %args = (
        Path      => $HTML::Mason::Commands::m->request_comp->path,
        Arguments => {},
        Anchor    => undef,
        Actions   => undef,
        Force     => 0,
        @_
    );
    my $has_actions = $args{'Actions'} && grep( defined, @{ $args{'Actions'} } );
    return unless $has_actions || $args{'Force'};

    my %arguments = %{ $args{'Arguments'} };

    if ( $has_actions ) {
        my $key = Digest::MD5::md5_hex( rand(1024) );
        my $actions_ref = [];
        if ( $session{"Actions"}{ $key } ) {
            $actions_ref = $session{"Actions"}{ $key };
        }
        push @{$actions_ref}, @{ $args{'Actions'} };

        RT::Interface::Web::Session::Set(
            Key    => 'Actions',
            SubKey => $key,
            Value  => $actions_ref,
        );

        $arguments{'results'} = $key;
    }

    $args{'Path'} =~ s!^/+!!;
    my $url = RT->Config->Get('WebURL') . $args{Path};

    if ( keys %arguments ) {
        $url .= '?'. $m->comp( '/Elements/QueryString', %arguments );
    }
    if ( $args{'Anchor'} ) {
        $url .= "#". $args{'Anchor'};
    }
    return RT::Interface::Web::Redirect($url);
}

=head2 MaybeRedirectToApproval Path => 'path', Whitelist => REGEX, ARGSRef => HASHREF

If the ticket specified by C<< $ARGSRef->{id} >> is an approval ticket,
redirect to the approvals display page, preserving any arguments.

C<Path>s matching C<Whitelist> are let through.

This is a no-op if the C<ForceApprovalsView> option isn't enabled.

=cut

sub MaybeRedirectToApproval {
    my %args = (
        Path        => $HTML::Mason::Commands::m->request_comp->path,
        ARGSRef     => {},
        Whitelist   => undef,
        @_
    );

    return unless RT::Interface::Web::RequestENV('REQUEST_METHOD') eq 'GET';

    my $id = $args{ARGSRef}->{id};

    if (    $id
        and RT->Config->Get('ForceApprovalsView')
        and not $args{Path} =~ /$args{Whitelist}/)
    {
        my $ticket = RT::Ticket->new( $session{'CurrentUser'} );
        $ticket->Load($id);

        # Type is undef for a ticket the current user cannot see
        if ($ticket and $ticket->id and lc($ticket->Type // '') eq 'approval') {
            MaybeRedirectForResults(
                Path      => "/Approvals/Display.html",
                Force     => 1,
                Anchor    => $args{ARGSRef}->{Anchor},
                Arguments => $args{ARGSRef},
            );
        }
    }
}

=head2 CreateTicket ARGS

Create a new ticket, using Mason's %ARGS.  returns @results.

=cut

sub CreateTicket {
    my %ARGS = (@_);

    my (@Actions);

    my $current_user = $session{'CurrentUser'};
    my $Ticket = delete $ARGS{TicketObj} || RT::Ticket->new( $current_user );

    my $Queue = RT::Queue->new( $current_user );
    unless ( $Queue->Load( $ARGS{'Queue'} ) ) {
        Abort('Queue not found', Code => HTTP::Status::HTTP_NOT_FOUND);
    }

    unless ( $Queue->CurrentUserHasRight('CreateTicket') ) {
        Abort('You have no permission to create tickets in that queue.', Code => HTTP::Status::HTTP_FORBIDDEN);
    }

    my $due;
    if ( defined $ARGS{'Due'} and $ARGS{'Due'} =~ /\S/ ) {
        $due = RT::Date->new( $current_user );
        $due->Set( Format => 'unknown', Value => $ARGS{'Due'} );
    }
    my $starts;
    if ( defined $ARGS{'Starts'} and $ARGS{'Starts'} =~ /\S/ ) {
        $starts = RT::Date->new( $current_user );
        $starts->Set( Format => 'unknown', Value => $ARGS{'Starts'} );
    }

    my $sigless = RT::Interface::Web::StripContent(
        Content        => $ARGS{Content},
        ContentType    => $ARGS{ContentType},
        StripSignature => 1,
        CurrentUser    => $current_user,
    );

    my $date_now = RT::Date->new( $current_user );
    $date_now->SetToNow;
    my $MIMEObj = MakeMIMEEntity(
        Subject => $ARGS{'Subject'},
        From    => $ARGS{'From'} || $current_user->EmailAddress,
        To      => $ARGS{'To'} || $Queue->CorrespondAddress
                               || RT->Config->Get('CorrespondAddress'),
        Cc      => $ARGS{'Cc'},
        Date    => $date_now->RFC2822(Timezone => 'user'),
        Body    => $sigless,
        Type    => $ARGS{'ContentType'},
        # Stick to "Mobile" for back compatibility, unless current interface is customized to something else
        RT->CurrentInterface eq 'Web' && RT::Interface::Web::MobileClient() ? ( Interface => 'Mobile' ) : (),
    );

    my @attachments;
    if ( my $tmp = $session{'Attachments'}{ $ARGS{'Token'} || '' } ) {
        push @attachments, grep $_, map $tmp->{$_}, sort keys %$tmp;

        unless ( $ARGS{'KeepAttachments'} or $Ticket->{DryRun} ) {
            RT::Interface::Web::Session::Delete(
                Key    => 'Attachments',
                SubKey => $ARGS{'Token'} || '',
            );
        }
    }
    if ( $ARGS{'Attachments'} ) {
        push @attachments, grep $_, map $ARGS{Attachments}->{$_}, sort keys %{ $ARGS{'Attachments'} };
    }

    if ( $ARGS{'AttachExisting'} ) {
        for my $id ( ref $ARGS{'AttachExisting'} eq 'ARRAY' ? @{ $ARGS{'AttachExisting'} } : $ARGS{'AttachExisting'} ) {
            my $attachment = RT::Attachment->new($current_user);
            $attachment->Load($id);
            if ( $attachment->Id && $attachment->Filename && $attachment->CurrentUserCanSee ) {
                push @attachments, $attachment->ContentAsMIME;
            }
            else {
                RT->Logger->warning("Invalid attachment #$id to attach");
            }
        }
    }

    if ( @attachments ) {
        $MIMEObj->make_multipart( 'mixed', Force => 1 );
        $MIMEObj->add_part( $_ ) foreach @attachments;
    }

    for my $argument (qw(Encrypt Sign)) {
        if ( defined $ARGS{ $argument } ) {
            $MIMEObj->head->replace( "X-RT-$argument" => $ARGS{$argument} ? 1 : 0 );
        }
    }

    my %create_args = (
        Type => $ARGS{'Type'} || 'ticket',
        Queue => $ARGS{'Queue'},
        SLA => $ARGS{'SLA'},
        InitialPriority => $ARGS{'InitialPriority'},
        FinalPriority   => $ARGS{'FinalPriority'},
        TimeLeft        => $ARGS{'TimeLeft'},
        TimeEstimated   => $ARGS{'TimeEstimated'},
        TimeWorked      => $ARGS{'TimeWorked'},
        Subject         => $ARGS{'Subject'},
        Description     => $ARGS{'Description'},
        Status          => $ARGS{'Status'},
        Due             => $due ? $due->ISO : undef,
        Starts          => $starts ? $starts->ISO : undef,
        MIMEObj         => $MIMEObj,
        SquelchMailTo   => $ARGS{'SquelchMailTo'},
        TransSquelchMailTo => $ARGS{'TransSquelchMailTo'},

        (map { $_ => $ARGS{$_} } $Queue->Roles),
        # note: name change
        Requestor       => $ARGS{'Requestors'},
    );

    my @txn_squelch;
    my @skip = ref $ARGS{'SkipNotification'} ? @{ $ARGS{'SkipNotification'} } : ( $ARGS{'SkipNotification'} || () );

    foreach my $type (qw(Requestor Cc AdminCc)) {
        push @txn_squelch, map $_->address, Email::Address->parse( $create_args{$type} )
            if grep $_ eq $type || $_ eq ( $type . 's' ), @skip;
    }
    foreach my $role (grep { /^RT::CustomRole-\d+$/ } @skip) {
        push @txn_squelch, map $_->address, Email::Address->parse( $create_args{$role} );
    }
    push @{$create_args{TransSquelchMailTo}}, @txn_squelch;

    if ( $ARGS{'AttachTickets'} ) {
        require RT::Action::SendEmail;
        RT::Action::SendEmail->AttachTickets( RT::Action::SendEmail->AttachTickets,
            ref $ARGS{'AttachTickets'}
            ? @{ $ARGS{'AttachTickets'} }
            : ( $ARGS{'AttachTickets'} ) );
    }

    my %cfs = ProcessObjectCustomFieldUpdatesForCreate(
        ARGSRef         => \%ARGS,
        ContextObject   => $Queue,
    );

    my %links = ProcessLinksForCreate( ARGSRef => \%ARGS );

    my ( $id, $Trans, $ErrMsg ) = $Ticket->Create(%create_args, %links, %cfs);

    unless ($id) {
        Abort($ErrMsg);
    }

    push( @Actions, split( "\n", $ErrMsg ) );
    unless ( $Ticket->CurrentUserHasRight('ShowTicket') ) {
        Abort( "No permission to view newly created ticket #" . $Ticket->id . ".", Code => HTTP::Status::HTTP_FORBIDDEN );
    }
    return ( $Ticket, @Actions );

}



=head2  LoadTicket id

Takes a ticket id as its only variable. if it's handed an array, it takes
the first value.

Returns an RT::Ticket object as the current user.

=cut

sub LoadTicket {
    my $id = shift;

    if ( ref($id) eq "ARRAY" ) {
        $id = $id->[0];
    }

    unless ($id) {
        Abort("No ticket specified", Code => HTTP::Status::HTTP_BAD_REQUEST);
    }

    my $Ticket = RT::Ticket->new( $session{'CurrentUser'} );
    $Ticket->Load($id);
    unless ( $Ticket->id ) {
        Abort("Could not load ticket $id", Code => HTTP::Status::HTTP_NOT_FOUND);
    }
    return $Ticket;
}

=head2 ProcessTicketAttachments TicketObj => $TicketObj, ARGSRef => $ARGSRef

Takes paramhash with fields ARGSRef and TicketObj.

=cut

sub ProcessTicketAttachments {
    my %args = (
        ARGSRef   => undef,
        TicketObj => undef,
        @_
    );

    my @results;
    if ( $args{ARGSRef}{AddAttachments} ) {
        my @attachments;
        if ( my $tmp = $session{'Attachments'}{ $args{'ARGSRef'}{'Token'} || '' } ) {
            push @attachments, grep $_, map $tmp->{$_}, sort keys %$tmp;

            RT::Interface::Web::Session::Delete(
                Key    => 'Attachments',
                SubKey => $args{'ARGSRef'}{'Token'} || '',
            );
        }

        for my $attachment (@attachments) {
            my ( $ret, $msg ) = $args{TicketObj}->AddAttachment( MIMEObj => $attachment );
            push @results, $msg if $msg;
        }
    }

    if ( $args{ARGSRef}{PinAttachments} ) {
        for my $id (
            ref $args{ARGSRef}{PinAttachments} eq 'ARRAY'
            ? @{ $args{ARGSRef}{PinAttachments} }
            : $args{ARGSRef}{PinAttachments}
            )
        {
            my $attachment = RT::Attachment->new( $session{CurrentUser} );
            $attachment->Load($id);
            my $object = $attachment->Id ? $attachment->TransactionObj->Object : undef;
            if (   $attachment->Id
                && $attachment->Filename
                && $attachment->CurrentUserCanSee
                && $object
                && $object->isa('RT::Ticket')
                && $object->Id == $args{TicketObj}->Id )
            {
                my ( $ret, $msg ) = $object->PinAttachment($attachment);
                push @results, $msg if $msg;
            }
            else {
                push @results, loc( 'Invalid attachment #[_1]', $id );
            }
        }
    }

    if ( $args{ARGSRef}{UnpinAttachments} ) {
        for my $id (
            ref $args{ARGSRef}{UnpinAttachments} eq 'ARRAY'
            ? @{ $args{ARGSRef}{UnpinAttachments} }
            : $args{ARGSRef}{UnpinAttachments}
            )
        {
            my $attachment = RT::Attachment->new( $session{CurrentUser} );
            $attachment->Load($id);
            my $object = $attachment->Id ? $attachment->TransactionObj->Object : undef;
            if (   $attachment->Id
                && $attachment->Filename
                && $attachment->CurrentUserCanSee
                && $object
                && $object->isa('RT::Ticket')
                && $object->Id == $args{TicketObj}->Id )
            {
                my ( $ret, $msg ) = $object->UnpinAttachment($attachment);
                push @results, $msg if $msg;
            }
            else {
                push @results, loc( 'Invalid attachment #[_1]', $id );
            }
        }
    }

    if ( $args{ARGSRef}{DeleteAttachments} ) {
        for my $id (
            ref $args{ARGSRef}{DeleteAttachments} eq 'ARRAY'
            ? @{ $args{ARGSRef}{DeleteAttachments} }
            : $args{ARGSRef}{DeleteAttachments}
            )
        {
            my $attachment = RT::Attachment->new( $session{CurrentUser} );
            $attachment->Load($id);
            my $object = $attachment->Id ? $attachment->TransactionObj->Object : undef;
            if (   $attachment->Id
                && $attachment->Filename
                && $attachment->CurrentUserCanSee
                && $object
                && $object->isa('RT::Ticket')
                && $object->Id == $args{TicketObj}->Id )
            {
                my ( $ret, $msg ) = $object->DeleteAttachment($attachment);
                push @results, $msg if $msg;
            }
            else {
                push @results, loc( 'Invalid attachment #[_1]', $id );
            }
        }
    }

    for my $arg ( grep {/^RenameAttachment-\d+$/} sort keys %{ $args{ARGSRef} } ) {
        my ($id)       = $arg =~ /^RenameAttachment-(\d+)/;
        my $new_name   = $args{ARGSRef}{$arg};
        my $attachment = RT::Attachment->new( $session{CurrentUser} );
        $attachment->Load($id);
        my $object = $attachment->Id ? $attachment->TransactionObj->Object : undef;
        if (   $attachment->Id
            && $attachment->Filename
            && $attachment->CurrentUserCanSee
            && $object
            && $object->isa('RT::Ticket')
            && $object->Id == $args{TicketObj}->Id )
        {
            # RenameAttachment migrates any pin to the new filename itself.
            my ( $ret, $msg ) = $object->RenameAttachment( $attachment, $new_name );
            push @results, $msg if $msg;
        }
        else {
            push @results, loc( 'Invalid attachment #[_1]', $id );
        }
    }

    return @results;
}


=head2 ProcessUpdateMessage

Takes paramhash with fields ARGSRef, TicketObj and SkipSignatureOnly.

Don't write message if it only contains current user's signature and
SkipSignatureOnly argument is true. Function anyway adds attachments
and updates time worked field even if skips message. The default value
is true.

=cut

sub ProcessUpdateMessage {

    my %args = (
        ARGSRef           => undef,
        TicketObj         => undef,
        SkipSignatureOnly => 1,
        @_
    );

    my @attachments;
    if ( my $tmp = $session{'Attachments'}{ $args{'ARGSRef'}{'Token'} || '' } ) {
        push @attachments, grep $_, map $tmp->{$_}, sort keys %$tmp;

        unless ( $args{'KeepAttachments'} or ( $args{TicketObj} and $args{TicketObj}{DryRun} ) ) {
            RT::Interface::Web::Session::Delete(
                Key    => 'Attachments',
                SubKey => $args{'ARGSRef'}{'Token'} || '',
            );
        }
    }
    if ( $args{ARGSRef}{'UpdateAttachments'} ) {
        push @attachments, grep $_, map $args{ARGSRef}->{UpdateAttachments}{$_},
                                   sort keys %{ $args{ARGSRef}->{'UpdateAttachments'} };
    }

    # Strip the signature
    $args{ARGSRef}->{UpdateContent} = RT::Interface::Web::StripContent(
        Content        => $args{ARGSRef}->{UpdateContent},
        ContentType    => $args{ARGSRef}->{UpdateContentType},
        StripSignature => $args{SkipSignatureOnly},
        CurrentUser    => $args{'TicketObj'}->CurrentUser,
    );

    # If, after stripping the signature, we have no message, move the
    # UpdateTimeWorked into adjusted TimeWorked, so that a later
    # ProcessBasics can deal -- then bail out.
    if (    not @attachments
        and not $args{ARGSRef}->{'AttachTickets'}
        and not length $args{ARGSRef}->{'UpdateContent'} )
    {
        if ( $args{ARGSRef}->{'UpdateTimeWorked'} ) {
            $args{ARGSRef}->{TimeWorked} = $args{TicketObj}->TimeWorked + delete $args{ARGSRef}->{'UpdateTimeWorked'};
        }
        return;
    }

    if ( ($args{ARGSRef}->{'UpdateSubject'}||'') eq ($args{'TicketObj'}->Subject || '') ) {
        $args{ARGSRef}->{'UpdateSubject'} = undef;
    }

    my $Message = MakeMIMEEntity(
        Subject => $args{ARGSRef}->{'UpdateSubject'},
        Body    => $args{ARGSRef}->{'UpdateContent'},
        Type    => $args{ARGSRef}->{'UpdateContentType'},
        # Stick to "Mobile" for back compatibility, unless current interface is customized to something else
        RT->CurrentInterface eq 'Web' && RT::Interface::Web::MobileClient() ? ( Interface => 'Mobile' ) : (),
    );

    $Message->head->replace( 'Message-ID' => Encode::encode( "UTF-8",
        RT::Interface::Email::GenMessageId( Ticket => $args{'TicketObj'} )
    ) );
    my $old_txn = RT::Transaction->new( $session{'CurrentUser'} );
    if ( $args{ARGSRef}->{'QuoteTransaction'} ) {
        $old_txn->Load( $args{ARGSRef}->{'QuoteTransaction'} );
    } else {
        $old_txn = $args{TicketObj}->Transactions->First();
    }

    if ( my $msg = $old_txn->Message->First ) {
        RT::Interface::Email::SetInReplyTo(
            Message   => $Message,
            InReplyTo => $msg,
            Ticket    => $args{'TicketObj'},
        );
    }

    if ( @attachments ) {
        $Message->make_multipart( 'mixed', Force => 1 );
        $Message->add_part( $_ ) foreach @attachments;
    }

    if ( $args{ARGSRef}->{'AttachTickets'} ) {
        require RT::Action::SendEmail;
        RT::Action::SendEmail->AttachTickets( RT::Action::SendEmail->AttachTickets,
            ref $args{ARGSRef}->{'AttachTickets'}
            ? @{ $args{ARGSRef}->{'AttachTickets'} }
            : ( $args{ARGSRef}->{'AttachTickets'} ) );
    }

    my %message_args = (
        Sign         => $args{ARGSRef}->{'Sign'},
        Encrypt      => $args{ARGSRef}->{'Encrypt'},
        MIMEObj      => $Message,
        TimeTaken    => $args{ARGSRef}->{'UpdateTimeWorked'},
        AttachExisting => $args{ARGSRef}->{'AttachExisting'},
        TimeWorkedDate => $args{ARGSRef}->{'TimeWorkedDate'},
    );

    _ProcessUpdateMessageRecipients(
        MessageArgs => \%message_args,
        %args,
    );

    my @results;
    if ( $args{ARGSRef}->{'UpdateType'} =~ /^(private|public)$/ ) {
        my ( $Transaction, $Description, $Object ) = $args{TicketObj}->Comment(%message_args);
        push( @results, $Description );
        $Object->UpdateCustomFields( %{ $args{ARGSRef} } ) if $Object;
    } elsif ( $args{ARGSRef}->{'UpdateType'} eq 'response' ) {
        my ( $Transaction, $Description, $Object ) = $args{TicketObj}->Correspond(%message_args);
        push( @results, $Description );
        $Object->UpdateCustomFields( %{ $args{ARGSRef} } ) if $Object;
    } else {
        push( @results,
            loc("Update type was neither correspondence nor comment.") . " " . loc("Update not recorded.") );
    }
    return @results;
}

sub _ProcessUpdateMessageRecipients {
    my %args = (
        ARGSRef           => undef,
        TicketObj         => undef,
        MessageArgs       => undef,
        @_,
    );

    my $bcc = $args{ARGSRef}->{'UpdateBcc'};
    my $cc  = $args{ARGSRef}->{'UpdateCc'};

    my $message_args = $args{MessageArgs};

    $message_args->{CcMessageTo} = $cc;
    $message_args->{BccMessageTo} = $bcc;

    my @txn_squelch;
    my @skip
        = ref $args{ARGSRef}->{'SkipNotification'}
        ? @{ $args{ARGSRef}->{'SkipNotification'} }
        : ( $args{ARGSRef}->{'SkipNotification'} || () );

    foreach my $type (qw(Cc AdminCc)) {
        if (grep $_ eq $type || $_ eq ( $type . 's' ), @skip) {
            push @txn_squelch, map $_->address, Email::Address->parse( $message_args->{$type} );
            push @txn_squelch, $args{TicketObj}->$type->MemberEmailAddresses;
            push @txn_squelch, $args{TicketObj}->QueueObj->$type->MemberEmailAddresses;
        }
    }
    for my $role (grep { /^RT::CustomRole-\d+$/ } @skip) {
        push @txn_squelch, map $_->address, Email::Address->parse( $message_args->{$role} );
        push @txn_squelch, $args{TicketObj}->RoleGroup($role)->MemberEmailAddresses;
        push @txn_squelch, $args{TicketObj}->QueueObj->RoleGroup($role)->MemberEmailAddresses;
    }
    if (grep $_ eq 'Requestor' || $_ eq 'Requestors', @skip) {
        push @txn_squelch, map $_->address, Email::Address->parse( $message_args->{Requestor} );
        push @txn_squelch, $args{TicketObj}->Requestors->MemberEmailAddresses;
    }

    push @txn_squelch, @{$args{ARGSRef}{SquelchMailTo}} if $args{ARGSRef}{SquelchMailTo};
    $message_args->{SquelchMailTo} = \@txn_squelch
        if @txn_squelch;

    $args{TicketObj}->{TransSquelchMailTo} ||= $message_args->{'SquelchMailTo'};

    unless ( $args{'ARGSRef'}->{'UpdateIgnoreAddressCheckboxes'} ) {
        foreach my $key ( keys %{ $args{ARGSRef} } ) {
            next unless $key =~ /^Update(Cc|Bcc)-(.*)$/;

            my $var   = ucfirst($1) . 'MessageTo';
            my $value = $2;
            if ( $message_args->{$var} ) {
                $message_args->{$var} .= ", $value";
            } else {
                $message_args->{$var} = $value;
            }
        }
    }
}

sub ProcessAttachments {
    my %args = (
        ARGSRef => {},
        Token   => '',
        # For back-compatibility, CheckSize is not enabled by default. But for
        # callers that mean to check returned values, it's safe to enable.
        CheckSize => wantarray ? 1 : 0,
        @_
    );

    my $token = $args{'ARGSRef'}{'Token'}
        ||= $args{'Token'} ||= Digest::MD5::md5_hex( rand(1024) );

    # deal with deleting uploaded attachments
    if ( my $del = $args{'ARGSRef'}{'DeleteAttach'} ) {
        foreach my $delete ( ref $del ? @$del : ($del) ) {
            RT::Interface::Web::Session::Delete(
                Key       => 'Attachments',
                SubKey    => $token,
                SubSubKey => $delete,
            );
        }
    }

    # store the uploaded attachment in session
    my $new = $args{'ARGSRef'}{'Attach'};
    if ( defined $new && length $new ) {
        my $attachment = MakeMIMEEntity(
            AttachmentFieldName => 'Attach'
        );

        # This needs to be decoded because the value is a reference;
        # hence it was not decoded along with all of the standard
        # arguments in DecodeARGS
        my $file_path = Encode::decode( "UTF-8", "$new");

        if ( $args{CheckSize} and my $max_size = RT->Config->Get( 'MaxAttachmentSize' ) ) {
            my $content = $attachment->bodyhandle->as_string;

            # The same encoding overhead as in Record.pm
            $max_size *= 3 / 4 if !$RT::Handle->BinarySafeBLOBs && $content =~ /\x00/;
            if ( length $content > $max_size ) {
                my $file_name = ( File::Spec->splitpath( $file_path ) )[ 2 ];
                return (
                    0,
                    loc(
                        "File '[_1]' size([_2] bytes) exceeds limit([_3] bytes)",
                        $file_name, length $content, $max_size
                    )
                );
            }
        }

        RT::Interface::Web::Session::Set(
            Key       => 'Attachments',
            SubKey    => $token,
            SubSubKey => $file_path,
            Value     => $attachment,
        );
    }

    return 1;
}


=head2 MakeMIMEEntity PARAMHASH

Takes a paramhash Subject, Body and AttachmentFieldName.

Also takes Form, Cc, Type, and ExtractImages as optional paramhash keys.

If ExtractImages is true(default value), it will extract images from the HTML
body and generate a corresponding "multiplart/related" entity that contains
the modified body and also extracted images.

  Returns a MIME::Entity.

=cut

sub MakeMIMEEntity {

    #TODO document what else this takes.
    my %args = (
        Subject             => undef,
        From                => undef,
        Cc                  => undef,
        Body                => undef,
        AttachmentFieldName => undef,
        Type                => undef,
        Interface           => undef,
        ExtractImages       => 1,
        @_,
    );

    my @images;
    if ( $args{ExtractImages} && ( $args{Type} // '' ) eq 'text/html' ) {
        ( $args{Body}, @images ) = RT::Interface::Web::ExtractImages( Content => $args{Body} );
    }

    my $Message = MIME::Entity->build(
        Type    => 'multipart/mixed',
        "Message-Id" => Encode::encode( "UTF-8", RT::Interface::Email::GenMessageId ),
        "X-RT-Interface" => $args{Interface} || RT->CurrentInterface,
        map { $_ => Encode::encode( "UTF-8", $args{ $_} ) }
            grep defined $args{$_}, qw(Subject From Cc To Date)
    );

    if ( defined $args{'Body'} && length $args{'Body'} ) {

        # Make the update content have no 'weird' newlines in it
        $args{'Body'} =~ s/\r\n/\n/gs;

        $Message->attach(
            Type    => $args{'Type'} || 'text/plain',
            Charset => 'UTF-8',
            Data    => Encode::encode( "UTF-8", $args{'Body'} ),
        );
    }

    if ( $args{'AttachmentFieldName'} ) {

        my $cgi_object = $m->cgi_object;
        my $filehandle = $cgi_object->upload( $args{'AttachmentFieldName'} );
        if ( defined $filehandle && length $filehandle ) {

            my ( @content, $buffer );
            while ( my $bytesread = read( $filehandle, $buffer, 4096 ) ) {
                push @content, $buffer;
            }

            my $uploadinfo = $cgi_object->uploadInfo($filehandle);

            my $filename = Encode::decode("UTF-8","$filehandle");
            $filename =~ s{^.*[\\/]}{};

            $Message->attach(
                Type     => $uploadinfo->{'Content-Type'},
                Filename => Encode::encode("UTF-8",$filename),
                Data     => \@content, # Bytes, as read directly from the file, above
            );
            if ( !$args{'Subject'} && !( defined $args{'Body'} && length $args{'Body'} ) ) {
                $Message->head->replace( 'Subject' => Encode::encode( "UTF-8", $filename ) );
            }

            # Attachment parts really shouldn't get a Message-ID or "interface"
            $Message->head->delete('Message-ID');
            $Message->head->delete('X-RT-Interface');
        }
    }

    $Message->make_singlepart;

    RT::I18N::SetMIMEEntityToUTF8($Message);    # convert text parts into utf-8

    if (@images) {
        $Message->make_multipart('related');
        # RFC2387 3.1 says that "type" must be specified
        $Message->head->mime_attr('Content-type.type' => 'text/html');
        for my $image (@images) {
            $Message->attach(
                Type         => $image->{content_type},
                Data         => $image->{content},
                Disposition  => 'inline',
                Id           => $image->{cid},
            );
        }
    }

    return ($Message);

}



=head2 ParseDateToISO

Takes a date in an arbitrary format.
Returns an ISO date and time in GMT

=cut

sub ParseDateToISO {
    my $date = shift;

    my $date_obj = RT::Date->new( $session{'CurrentUser'} );
    $date_obj->Set(
        Format => 'unknown',
        Value  => $date
    );
    return ( $date_obj->ISO );
}



sub ProcessACLChanges {
    my $ARGSref = shift;

    #XXX: why don't we get ARGSref like in other Process* subs?

    my @results;

    foreach my $arg ( keys %$ARGSref ) {
        next unless ( $arg =~ /^(GrantRight|RevokeRight)-(\d+)-(.+?)-(\d+)$/ );

        my ( $method, $principal_id, $object_type, $object_id ) = ( $1, $2, $3, $4 );

        my @rights;
        if ( UNIVERSAL::isa( $ARGSref->{$arg}, 'ARRAY' ) ) {
            @rights = @{ $ARGSref->{$arg} };
        } else {
            @rights = $ARGSref->{$arg};
        }
        @rights = grep $_, @rights;
        next unless @rights;

        my $principal = RT::Principal->new( $session{'CurrentUser'} );
        $principal->Load($principal_id);

        my $obj;
        if ( $object_type eq 'RT::System' ) {
            $obj = $RT::System;
        } elsif ( $object_type->DOES('RT::Record::Role::Rights') ) {
            $obj = $object_type->new( $session{'CurrentUser'} );
            $obj->Load($object_id);
            unless ( $obj->id ) {
                $RT::Logger->error("couldn't load $object_type #$object_id");
                next;
            }
        } else {
            $RT::Logger->error("object type '$object_type' is incorrect");
            push( @results, loc("System Error") . ': ' . loc( "Rights could not be granted for [_1]", $object_type ) );
            next;
        }

        foreach my $right (@rights) {
            my ( $val, $msg ) = $principal->$method( Object => $obj, Right => $right );
            push( @results, $msg );
        }
    }

    return (@results);
}


=head2 ProcessACLs

ProcessACLs expects values from a series of checkboxes that describe the full
set of rights a principal should have on an object.

It expects form inputs with names like SetRights-PrincipalId-ObjType-ObjId
instead of with the prefixes Grant/RevokeRight.  Each input should be an array
listing the rights the principal should have, and ProcessACLs will modify the
current rights to match.  Additionally, the previously unused CheckACL input
listing PrincipalId-ObjType-ObjId is now used to catch cases when all the
rights are removed from a principal and as such no SetRights input is
submitted.

=cut

sub ProcessACLs {
    my $ARGSref = shift;
    my (%state, @results);

    my $CheckACL = $ARGSref->{'CheckACL'};
    my @check = grep { defined } (ref $CheckACL eq 'ARRAY' ? @$CheckACL : $CheckACL);

    # Check if we want to grant rights to a previously rights-less user
    for my $type (qw(user group)) {
        my $principal = _ParseACLNewPrincipal($ARGSref, $type)
            or next;

        unless ($principal->PrincipalId) {
            push @results, loc("Couldn't load the specified principal");
            next;
        }

        my $principal_id = $principal->PrincipalId;

        # Turn our addprincipal rights spec into a real one
        for my $arg (keys %$ARGSref) {
            next unless $arg =~ /^SetRights-addprincipal-(.+?-\d+)$/;

            my $tuple = "$principal_id-$1";
            my $key   = "SetRights-$tuple";

            # If we have it already, that's odd, but merge them
            if (grep { $_ eq $tuple } @check) {
                $ARGSref->{$key} = [
                    (ref $ARGSref->{$key} eq 'ARRAY' ? @{$ARGSref->{$key}} : $ARGSref->{$key}),
                    (ref $ARGSref->{$arg} eq 'ARRAY' ? @{$ARGSref->{$arg}} : $ARGSref->{$arg}),
                ];
            } else {
                $ARGSref->{$key} = $ARGSref->{$arg};
                push @check, $tuple;
            }
        }
    }

    # Build our rights state for each Principal-Object tuple
    foreach my $arg ( keys %$ARGSref ) {
        next unless $arg =~ /^SetRights-(\d+-.+?-\d+)$/;

        my $tuple  = $1;
        my $value  = $ARGSref->{$arg};
        my @rights = grep { $_ } (ref $value eq 'ARRAY' ? @$value : $value);
        next unless @rights;

        $state{$tuple} = { map { $_ => 1 } @rights };
    }

    foreach my $tuple (List::MoreUtils::uniq @check) {
        next unless $tuple =~ /^(\d+)-(.+?)-(\d+)$/;

        my ( $principal_id, $object_type, $object_id ) = ( $1, $2, $3 );

        my $principal = RT::Principal->new( $session{'CurrentUser'} );
        $principal->Load($principal_id);

        my $obj;
        if ( $object_type eq 'RT::System' ) {
            $obj = $RT::System;
        } elsif ( $object_type->DOES('RT::Record::Role::Rights') ) {
            $obj = $object_type->new( $session{'CurrentUser'} );
            $obj->Load($object_id);
            unless ( $obj->id ) {
                $RT::Logger->error("couldn't load $object_type #$object_id");
                next;
            }
        } else {
            $RT::Logger->error("object type '$object_type' is incorrect");
            push( @results, loc("System Error") . ': ' . loc( "Rights could not be granted for [_1]", $object_type ) );
            next;
        }

        my $acls = RT::ACL->new($session{'CurrentUser'});
        $acls->LimitToObject( $obj );
        $acls->LimitToPrincipal( Id => $principal_id );

        while ( my $ace = $acls->Next ) {
            my $right = $ace->RightName;

            # Has right and should have right
            next if delete $state{$tuple}->{$right};

            # Has right and shouldn't have right
            my ($val, $msg) = $principal->RevokeRight( Object => $obj, Right => $right );
            push @results, $msg;
        }

        # For everything left, they don't have the right but they should
        for my $right (keys %{ $state{$tuple} || {} }) {
            delete $state{$tuple}->{$right};
            my ($val, $msg) = $principal->GrantRight( Object => $obj, Right => $right );
            push @results, $msg;
        }

        # Check our state for leftovers
        if ( keys %{ $state{$tuple} || {} } ) {
            my $missed = join '|', %{$state{$tuple} || {}};
            $RT::Logger->warn(
               "Uh-oh, it looks like we somehow missed a right in "
              ."ProcessACLs.  Here's what was leftover: $missed"
            );
        }
    }

    return (@results);
}

=head2 _ParseACLNewPrincipal

Takes a hashref of C<%ARGS> and a principal type (C<user> or C<group>).  Looks
for the presence of rights being added on a principal of the specified type,
and returns undef if no new principal is being granted rights.  Otherwise loads
up an L<RT::User> or L<RT::Group> object and returns it.  Note that the object
may not be successfully loaded, and you should check C<->id> yourself.

=cut

sub _ParseACLNewPrincipal {
    my $ARGSref = shift;
    my $type    = lc shift;
    my $key     = "AddPrincipalForRights-$type";

    return unless $ARGSref->{$key};

    my $principal;
    if ( $type eq 'user' ) {
        $principal = RT::User->new( $session{'CurrentUser'} );
        $principal->LoadByCol( Name => $ARGSref->{$key} );
    }
    elsif ( $type eq 'group' ) {
        $principal = RT::Group->new( $session{'CurrentUser'} );
        $principal->LoadUserDefinedGroup( $ARGSref->{$key} );
    }
    return $principal;
}


=head2 UpdateRecordObj ( ARGSRef => \%ARGS, Object => RT::Record, AttributesRef => \@attribs)

@attribs is a list of ticket fields to check and update if they differ from the  B<Object>'s current values. ARGSRef is a ref to HTML::Mason's %ARGS.

Returns an array of success/failure messages

=cut

sub UpdateRecordObject {
    my %args = (
        ARGSRef         => undef,
        AttributesRef   => undef,
        Object          => undef,
        AttributePrefix => undef,
        @_
    );

    my $Object  = $args{'Object'};
    my @results = $Object->Update(
        AttributesRef   => $args{'AttributesRef'},
        ARGSRef         => $args{'ARGSRef'},
        AttributePrefix => $args{'AttributePrefix'},
    );

    return (@results);
}



sub ProcessCustomFieldUpdates {
    my %args = (
        CustomFieldObj => undef,
        ARGSRef        => undef,
        @_
    );

    my $Object  = $args{'CustomFieldObj'};
    my $ARGSRef = $args{'ARGSRef'};

    my @attribs = qw(Name Type Description Queue SortOrder);
    my @results = UpdateRecordObject(
        AttributesRef => \@attribs,
        Object        => $Object,
        ARGSRef       => $ARGSRef
    );

    my $prefix = "CustomField-" . $Object->Id;
    if ( $ARGSRef->{"$prefix-AddValue-Name"} ) {
        my ( $addval, $addmsg ) = $Object->AddValue(
            Name        => $ARGSRef->{"$prefix-AddValue-Name"},
            Description => $ARGSRef->{"$prefix-AddValue-Description"},
            SortOrder   => $ARGSRef->{"$prefix-AddValue-SortOrder"},
        );
        push( @results, $addmsg );
    }

    my @delete_values
        = ( ref $ARGSRef->{"$prefix-DeleteValue"} eq 'ARRAY' )
        ? @{ $ARGSRef->{"$prefix-DeleteValue"} }
        : ( $ARGSRef->{"$prefix-DeleteValue"} );

    foreach my $id (@delete_values) {
        next unless defined $id;
        my ( $err, $msg ) = $Object->DeleteValue($id);
        push( @results, $msg );
    }

    my $vals = $Object->Values();
    while ( my $cfv = $vals->Next() ) {
        if ( my $so = $ARGSRef->{ "$prefix-SortOrder" . $cfv->Id } ) {
            if ( $cfv->SortOrder != $so ) {
                my ( $err, $msg ) = $cfv->SetSortOrder($so);
                push( @results, $msg );
            }
        }
    }

    return (@results);
}

=head2 ProcessTicketOwnerUpdate ( TicketObj => $Ticket, ARGSRef => \%ARGS );

Processes just Owner updates on the provided ticket, based
on the provided ARGS.

Returns an array of results messages.

=cut

sub ProcessTicketOwnerUpdate {

    my %args = (
        TicketObj => undef,
        ARGSRef   => undef,
        @_
    );

    my $TicketObj = $args{'TicketObj'};
    my $ARGSRef   = $args{'ARGSRef'};
    my @results;

    my $OrigOwner = $TicketObj->Owner;

    # Canonicalize Owner to ID if it's not numeric
    if ( $ARGSRef->{'Owner'} and ( $ARGSRef->{'Owner'} !~ /^(\d+)$/ ) ) {
        my $temp = RT::User->new(RT->SystemUser);
        $temp->Load( $ARGSRef->{'Owner'} );
        if ( $temp->id ) {
            $ARGSRef->{'Owner'} = $temp->Id;
        }
    }

    # We special case owner changing, so we can use ForceOwnerChange
    if ( $ARGSRef->{'Owner'}
      && $ARGSRef->{'Owner'} !~ /\D/
      && ( $OrigOwner != $ARGSRef->{'Owner'} ) ) {
        my ($ChownType);
        if ( $ARGSRef->{'ForceOwnerChange'} ) {
            $ChownType = "Force";
        }
        else {
            $ChownType = "Set";
        }

        my ( $val, $msg ) = $TicketObj->SetOwner( $ARGSRef->{'Owner'}, $ChownType );
        push( @results, $msg );
    }

    return (@results);
}

=head2 ProcessTicketBasics ( TicketObj => $Ticket, ARGSRef => \%ARGS );

Returns an array of results messages.

=cut

# ProcessTicketOwnerUpdate updates Owner only and was created to run
# earlier in the ticket update process. Keep Owner update code here
# also for any existing code that might call ProcessTicketBasics.
#
# If ProcessTicketOwnerUpdate handles the update first, it should be
# a noop here.
#
# ProcessTicketTimes is similar: it updates Time fields only so we can
# separate Times from Basics and refresh the 2 widgets independently.

sub ProcessTicketBasics {

    my %args = (
        TicketObj => undef,
        ARGSRef   => undef,
        @_
    );

    my $TicketObj = $args{'TicketObj'};
    my $ARGSRef   = $args{'ARGSRef'};

    my $OrigOwner = $TicketObj->Owner;

    # Set basic fields
    my @attribs = qw(
        Subject
        FinalPriority
        Priority
        TimeEstimated
        TimeLeft
        Type
        Status
        Queue
        SLA
    );

    # Canonicalize Queue and Owner to their IDs if they aren't numeric
    for my $field (qw(Queue Owner)) {
        if ( $ARGSRef->{$field} and ( $ARGSRef->{$field} !~ /^(\d+)$/ ) ) {
            my $class = $field eq 'Owner' ? "RT::User" : "RT::$field";
            my $temp = $class->new(RT->SystemUser);
            $temp->Load( $ARGSRef->{$field} );
            if ( $temp->id ) {
                $ARGSRef->{$field} = $temp->id;
            }
        }
    }

    # Status isn't a field that can be set to a null value.
    # RT core complains if you try
    delete $ARGSRef->{'Status'} unless $ARGSRef->{'Status'};

    # Priorities can not be set to a null value.
    # This makes "Unchanged" option work as expected on ticket update page.
    for my $field (qw/Priority InitialPriority FinalPriority/) {
        delete $ARGSRef->{$field} unless defined $ARGSRef->{$field} && length $ARGSRef->{$field};
    }

    my @results = UpdateRecordObject(
        AttributesRef => \@attribs,
        Object        => $TicketObj,
        ARGSRef       => $ARGSRef,
    );

    if ( defined($ARGSRef->{'TimeWorked'}) && ($ARGSRef->{'TimeWorked'} || 0) != $TicketObj->TimeWorked ) {
        my $time_worker = $ARGSRef->{'TimeWorker'} || $session{'CurrentUser'}->Id;
        my ( $val, $msg, $txn ) = $TicketObj->SetTimeWorked( $ARGSRef->{'TimeWorked'}, $time_worker, $ARGSRef->{'TimeWorkedDate'} );
        push( @results, $msg );
        $txn->UpdateCustomFields( %$ARGSRef) if $txn;
    }

    # We special case owner changing, so we can use ForceOwnerChange
    if ( $ARGSRef->{'Owner'}
      && $ARGSRef->{'Owner'} !~ /\D/
      && ( $OrigOwner != $ARGSRef->{'Owner'} ) ) {
        my ($ChownType);
        if ( $ARGSRef->{'ForceOwnerChange'} ) {
            $ChownType = "Force";
        }
        else {
            $ChownType = "Set";
        }

        my ( $val, $msg ) = $TicketObj->SetOwner( $ARGSRef->{'Owner'}, $ChownType );
        push( @results, $msg );
    }

    # }}}

    return (@results);
}

=head2 ProcessTicketTimes ( TicketObj => $Ticket, ARGSRef => \%ARGS );

Returns an array of results messages.

=cut

sub ProcessTicketTimes {
    my %args = (
        TicketObj => undef,
        ARGSRef   => undef,
        @_
    );

    my $TicketObj = $args{'TicketObj'};
    my $ARGSRef   = $args{'ARGSRef'};

    # Set basic fields
    my @attribs = qw(
        TimeEstimated
        TimeLeft
    );

    my @results = UpdateRecordObject(
        AttributesRef => \@attribs,
        Object        => $TicketObj,
        ARGSRef       => $ARGSRef,
    );

    if ( defined($ARGSRef->{'TimeWorked'}) && ($ARGSRef->{'TimeWorked'} || 0) != $TicketObj->TimeWorked ) {
        my $time_worker = $ARGSRef->{'TimeWorker'} || $session{'CurrentUser'}->Id;
        my ( $val, $msg, $txn ) = $TicketObj->SetTimeWorked( $ARGSRef->{'TimeWorked'}, $time_worker, $ARGSRef->{'TimeWorkedDate'} );
        push( @results, $msg );
        $txn->UpdateCustomFields( %$ARGSRef) if $txn;
    }

    return @results;
}

=head2 ProcessTicketDescription ( TicketObj => $Ticket, ARGSRef => \%ARGS );

Returns an array of results messages.

=cut

sub ProcessTicketDescription {

    my %args = (
        TicketObj => undef,
        ARGSRef   => undef,
        @_
    );

    my $TicketObj = $args{'TicketObj'};
    my $ARGSRef   = $args{'ARGSRef'};

    # Set basic fields
    my @attribs = qw( Description );

    my @results = UpdateRecordObject(
        AttributesRef => \@attribs,
        Object        => $TicketObj,
        ARGSRef       => $ARGSRef,
    );

    return (@results);
}

sub ProcessTicketReminders {
    my %args = (
        TicketObj => undef,
        ARGSRef   => undef,
        @_
    );

    my $Ticket = $args{'TicketObj'};
    my $args   = $args{'ARGSRef'};
    my @results;

    my $reminder_collection = $Ticket->Reminders->Collection;

    if ( $args->{'update-reminders'} ) {
        while ( my $reminder = $reminder_collection->Next ) {
            my $resolve_status = $reminder->LifecycleObj->ReminderStatusOnResolve;
            my ( $status, $msg, $old_subject, @subresults );
            if (   $reminder->Status ne $resolve_status
                && $args->{ 'Complete-Reminder-' . $reminder->id } )
            {
                ( $status, $msg ) = $Ticket->Reminders->Resolve($reminder);
                push @subresults, $msg;
            }
            elsif ( $reminder->Status eq $resolve_status
                && !$args->{ 'Complete-Reminder-' . $reminder->id } )
            {
                ( $status, $msg ) = $Ticket->Reminders->Open($reminder);
                push @subresults, $msg;
            }

            if (
                exists( $args->{ 'Reminder-Subject-' . $reminder->id } )
                && ( $reminder->Subject ne
                    $args->{ 'Reminder-Subject-' . $reminder->id } )
              )
            {
                $old_subject = $reminder->Subject;
                ( $status, $msg ) =
                  $reminder->SetSubject(
                    $args->{ 'Reminder-Subject-' . $reminder->id } );
                push @subresults, $msg;
            }

            if (
                exists( $args->{ 'Reminder-Owner-' . $reminder->id } )
                && ( $reminder->Owner !=
                    $args->{ 'Reminder-Owner-' . $reminder->id } )
              )
            {
                ( $status, $msg ) =
                  $reminder->SetOwner(
                    $args->{ 'Reminder-Owner-' . $reminder->id }, "Force" );
                push @subresults, $msg;
            }

            if ( exists( $args->{ 'Reminder-Due-' . $reminder->id } )
                && $args->{ 'Reminder-Due-' . $reminder->id } ne '' )
            {
                my $DateObj = RT::Date->new( $session{'CurrentUser'} );
                my $due     = $args->{ 'Reminder-Due-' . $reminder->id };

                $DateObj->Set(
                    Format => 'unknown',
                    Value  => $due,
                );
                if ( $DateObj->Unix != $reminder->DueObj->Unix ) {
                    ( $status, $msg ) = $reminder->SetDue( $DateObj->ISO );
                    push @subresults, $msg;
                }
            }

            push @results, map {
                loc( "Reminder '[_1]': [_2]", $old_subject || $reminder->Subject, $_ )
            } @subresults;
        }
    }

    if ( $args->{'NewReminder-Subject'} ) {
        my $due_obj = RT::Date->new( $session{'CurrentUser'} );
        $due_obj->Set(
          Format => 'unknown',
          Value => $args->{'NewReminder-Due'}
        );
        my ( $status, $msg ) = $Ticket->Reminders->Add(
            Subject => $args->{'NewReminder-Subject'},
            Owner   => $args->{'NewReminder-Owner'},
            Due     => $due_obj->ISO
        );
        if ( $status ) {
            push @results,
              loc( "Reminder '[_1]': [_2]", $args->{'NewReminder-Subject'}, loc("Created") )
        }
        else {
            push @results, $msg;
        }
    }
    return @results;
}

sub _ValidateConsistentCustomFieldValues {
    my $cf = shift;
    my $args = shift;
    my $ok = 1;

    my @groupings = sort keys %$args;
    return ($ok, undef) unless @groupings;
    my $default_grouping = $groupings[0]; # Default to use if multiple are submitted

    if (@groupings > 1) {
        # Check for consistency, in case of JS fail
        for my $key (qw/AddValue Value Values DeleteValues DeleteValueIds/) {
            my $base = $args->{$groupings[0]}{$key};
            $base = [ $base ] unless ref $base;
            for my $grouping (@groupings[1..$#groupings]) {
                my $other = $args->{$grouping}{$key};
                $other = [ $other ] unless ref $other;
                next unless grep {$_} List::MoreUtils::pairwise {
                    no warnings qw(uninitialized);
                    $a ne $b
                } @{$base}, @{$other};

                RT::Logger->warn("CF $cf submitted with multiple differing values");
                $ok = 0;
            }
        }
    }

    return ($ok, $default_grouping);
}

sub ProcessObjectCustomFieldUpdates {
    my %args    = @_;
    my $ARGSRef = $args{'ARGSRef'};
    my @results;

    # Build up a list of objects that we want to work with
    my %custom_fields_to_mod = _ParseObjectCustomFieldArgs($ARGSRef);

    # For each of those objects
    foreach my $class ( keys %custom_fields_to_mod ) {
        foreach my $id ( keys %{ $custom_fields_to_mod{$class} } ) {
            my $Object = $args{'Object'};
            $Object = $class->new( $session{'CurrentUser'} )
                unless $Object
                    && ref $Object eq $class
                    && ( !$id || ( $Object->id || 0 ) == $id );

            # skip if we have no object to update
            next unless $id || $Object->id;

            $Object->Load($id) unless ( $Object->id || 0 ) == $id;
            unless ( $Object->id ) {
                $RT::Logger->warning("Couldn't load object $class #$id");
                next;
            }

            foreach my $cf ( keys %{ $custom_fields_to_mod{$class}{$id} } ) {
                my $CustomFieldObj = RT::CustomField->new( $session{'CurrentUser'} );
                $CustomFieldObj->SetContextObject($Object);
                $CustomFieldObj->LoadById($cf);
                unless ( $CustomFieldObj->id ) {
                    $RT::Logger->warning("Couldn't load custom field #$cf");
                    next;
                }

                # In the case of inconsistent CFV submission,
                # we'll get the 1st grouping in the hash, alphabetically
                my ($ret, $grouping) = _ValidateConsistentCustomFieldValues($cf, $custom_fields_to_mod{$class}{$id}{$cf});

                push @results,
                    _ProcessObjectCustomFieldUpdates(
                        Prefix => GetCustomFieldInputNamePrefix(
                            Object      => $Object,
                            CustomField => $CustomFieldObj,
                            Grouping    => $grouping,
                        ),
                        Object      => $Object,
                        CustomField => $CustomFieldObj,
                        ARGS        => $custom_fields_to_mod{$class}{$id}{$cf}{ $grouping },
                    );
            }
        }
    }
    return @results;
}

sub _ParseObjectCustomFieldArgs {
    my $ARGSRef = shift || {};
    my %args = (
        IncludeBulkUpdate => 0,
        @_,
    );
    my %custom_fields_to_mod;

    foreach my $arg ( keys %$ARGSRef ) {

        # format: Object-<object class>-<object id>-CustomField[:<grouping>]-<CF id>-<commands>
        # you can use GetCustomFieldInputName to generate the complement input name
        # or if IncludeBulkUpdate: Bulk-<Add or Delete>-CustomField[:<grouping>]-<CF id>-<commands>
        next unless $arg =~ /^Object-([\w:]+)-(\d*)-CustomField(?::(\w+))?-(\d+)-(.*)$/
                 || ($args{IncludeBulkUpdate} && $arg =~ /^Bulk-(?:Add|Delete)-()()CustomField(?::(\w+))?-(\d+)-(.*)$/);
        # need two empty groups because we must consume $1 and $2 with empty
        # class and ID

        # For each of those objects, find out what custom fields we want to work with.
        #                   Class     ID     CF  grouping command
        $custom_fields_to_mod{$1}{ $2 || 0 }{$4}{$3 || ''}{$5} = $ARGSRef->{$arg};
    }

    return wantarray ? %custom_fields_to_mod : \%custom_fields_to_mod;
}

sub _ProcessObjectCustomFieldUpdates {
    my %args    = @_;
    my $cf      = $args{'CustomField'};
    my $cf_type = $cf->Type || '';

    # Remove blank Values since the magic field will take care of this. Sometimes
    # the browser gives you a blank value which causes CFs to be processed twice
    if (   defined $args{'ARGS'}->{'Values'}
        && !length $args{'ARGS'}->{'Values'}
        && ($args{'ARGS'}->{'Values-Magic'}) )
    {
        delete $args{'ARGS'}->{'Values'};
    }

    if ($cf_type eq 'HTML') {
        # this field is needed only to create the ckeditor
        delete $args{'ARGS'}->{'ValuesType'};
    }

    my @results;
    foreach my $arg ( keys %{ $args{'ARGS'} } ) {

        # skip category argument
        next if $arg =~ /-Category$/;

        # since http won't pass in a form element with a null value, we need
        # to fake it
        if ( $arg =~ /-Magic$/ ) {

            # We don't care about the magic, if there's really a values element;
            next if defined $args{'ARGS'}->{'Value'}  && length $args{'ARGS'}->{'Value'};
            next if defined $args{'ARGS'}->{'Values'} && length $args{'ARGS'}->{'Values'};

            # "Empty" values does not mean anything for Image and Binary fields
            next if $cf_type =~ /^(?:Image|Binary)$/;

            $arg = 'Values';
            $args{'ARGS'}->{'Values'} = undef;
        }

        my @values = _NormalizeObjectCustomFieldValue(
            CustomField => $cf,
            Param       => $args{'Prefix'} . $arg,
            Value       => $args{'ARGS'}->{$arg}
        );

        # "Empty" values still don't mean anything for Image and Binary fields
        next if $cf_type =~ /^(?:Image|Binary)$/ and not @values;

        if ( $arg eq 'AddValue' || $arg eq 'Value' ) {
            foreach my $value (@values) {
                next if $args{'Object'}->CustomFieldValueIsEmpty(
                    Field => $cf,
                    Value => $value,
                );
                my ( $val, $msg ) = $args{'Object'}->AddCustomFieldValue(
                    Field => $cf->id,
                    Value => $value
                );
                push( @results, $msg ) if $msg;
            }
        } elsif ( $arg eq 'Upload' ) {
            my ( $val, $msg ) = $args{'Object'}->AddCustomFieldValue( %{$values[0]}, Field => $cf, );
            push( @results, $msg ) if $msg;
        } elsif ( $arg eq 'DeleteValues' ) {
            foreach my $value (@values) {
                my ( $val, $msg ) = $args{'Object'}->DeleteCustomFieldValue(
                    Field => $cf,
                    Value => $value,
                );
                push( @results, $msg );
            }
        } elsif ( $arg eq 'DeleteValueIds' ) {
            foreach my $value (@values) {
                my ( $val, $msg ) = $args{'Object'}->DeleteCustomFieldValue(
                    Field   => $cf,
                    ValueId => $value,
                );
                push( @results, $msg );
            }
        } elsif ( $arg eq 'Values' ) {
            my $cf_values = $args{'Object'}->CustomFieldValues( $cf->id );

            my %values_hash;
            foreach my $value (@values) {
                if ( my $entry = $cf_values->HasEntry($value) ) {
                    $values_hash{ $entry->id } = 1;
                    next;
                }

                next if $args{'Object'}->CustomFieldValueIsEmpty(
                    Field => $cf,
                    Value => $value,
                );

                my ( $val, $msg ) = $args{'Object'}->AddCustomFieldValue(
                    Field => $cf,
                    Value => $value
                );
                push( @results, $msg ) if $msg;
                $values_hash{$val} = 1 if $val;
            }

            $cf_values->RedoSearch;
            while ( my $cf_value = $cf_values->Next ) {
                next if $values_hash{ $cf_value->id };

                my ( $val, $msg ) = $args{'Object'}->DeleteCustomFieldValue(
                    Field   => $cf,
                    ValueId => $cf_value->id
                );
                push( @results, $msg );
            }
        } else {
            push(
                @results,
                loc("User asked for an unknown update type for custom field [_1] for [_2] object #[_3]",
                    $cf->Name, ref $args{'Object'},
                    $args{'Object'}->id
                )
            );
        }
    }
    return @results;
}

sub ProcessObjectCustomFieldUpdatesForCreate {
    my %args = (
        ARGSRef         => {},
        ContextObject   => undef,
        @_
    );
    my $context = $args{'ContextObject'};
    my %parsed;
    my %custom_fields = _ParseObjectCustomFieldArgs( $args{'ARGSRef'} );

    for my $class (keys %custom_fields) {
        # we're only interested in new objects, so only look at $id == 0
        for my $cfid (keys %{ $custom_fields{$class}{0} || {} }) {
            my $cf = RT::CustomField->new( $session{'CurrentUser'} );
            $cf->{include_set_initial} = 1;
            if ($context) {
                my $system_cf = RT::CustomField->new( RT->SystemUser );
                $system_cf->LoadById($cfid);
                if ($system_cf->ValidateContextObject($context)) {
                    $cf->SetContextObject($context);
                } else {
                    RT->Logger->error(
                        sprintf "Invalid context object %s (%d) for CF %d; skipping CF",
                                ref $context, $context->id, $system_cf->id
                    );
                    next;
                }
            }
            $cf->LoadById($cfid);

            unless ($cf->id) {
                RT->Logger->warning("Couldn't load custom field #$cfid");
                next;
            }

            my @groupings = sort keys %{ $custom_fields{$class}{0}{$cfid} };
            if (@groupings > 1) {
                # Check for consistency, in case of JS fail
                for my $key (qw/AddValue Value Values DeleteValues DeleteValueIds/) {
                    warn "CF $cfid submitted with multiple differing $key"
                        if grep {($custom_fields{$class}{0}{$cfid}{$_}{$key} || '')
                             ne  ($custom_fields{$class}{0}{$cfid}{$groupings[0]}{$key} || '')}
                            @groupings;
                }
                # We'll just be picking the 1st grouping in the hash, alphabetically
            }

            my @values;
            my $name_prefix = GetCustomFieldInputNamePrefix(
                CustomField => $cf,
                Grouping    => $groupings[0],
            );
            while (my ($arg, $value) = each %{ $custom_fields{$class}{0}{$cfid}{$groupings[0]} }) {
                # Values-Magic doesn't matter on create; no previous values are being removed
                # Category is irrelevant for the actual value
                # ValuesType is only used for display
                next if $arg =~ /-Magic$/ or $arg =~ /-Category$/ or $arg eq 'ValuesType';

                push @values,
                    _NormalizeObjectCustomFieldValue(
                    CustomField => $cf,
                    Param       => $name_prefix . $arg,
                    Value       => $value,
                    );
            }

            if (@values) {
                if ( $class eq 'RT::Transaction' ) {
                    $parsed{"Object-RT::Transaction--CustomField-$cfid"} = \@values;
                }
                else {
                    $parsed{"CustomField-$cfid"} = \@values if @values;
                }
            }
        }
    }

    return wantarray ? %parsed : \%parsed;
}

sub _NormalizeObjectCustomFieldValue {
    my %args    = (
        Param   => "",
        @_
    );
    my $cf_type = $args{CustomField}->Type;
    my @values  = ();

    if ( ref $args{'Value'} eq 'ARRAY' ) {
        @values = @{ $args{'Value'} };
    } elsif ( $cf_type =~ /text|html/i ) {    # Text, HTML, and Wikitext
        @values = ( $args{'Value'} );
    } elsif ( $cf_type =~ /autocomplete/i && !$args{CustomField}->MaxValues  ) {
        # Separate values by newlines(back compatibility) or by ",  "
        @values = split /\r*\n|,  /, $args{'Value'} if defined $args{'Value'};
    } else {
        @values = split /\r*\n/, $args{'Value'}
            if defined $args{'Value'};
    }
    @values = grep length, map {
        s/\r+\n/\n/g;
        s/^\s+//;
        s/\s+$//;
        $_;
        }
        grep defined, @values;

    if ($args{'Param'} =~ /-Upload$/ and $cf_type =~ /^(Image|Binary)$/) {
        @values = _UploadedFile( $args{'Param'} ) || ();
    }

    # checking $values[0] is enough as Text/WikiText/HTML only support one value
    if ( $values[0] && $args{CustomField}->Type =~ /^(?:Text|WikiText|HTML)$/ ) {
        my $scrub_config = RT->Config->Get('ScrubCustomFieldOnSave') || {};
        my $msg          = loc( '[_1] scrubbed', $args{CustomField}->Name );

        # Scrubbed message could already exist as _NormalizeObjectCustomFieldValue can run multiple
        # times for a cf, e.g. in both /Elements/ValidateCustomFields and _ProcessObjectCustomFieldUpdates.
        if (
            (
                $scrub_config->{
                    $args{CustomField}->ObjectTypeFromLookupType( $args{CustomField}->__Value('LookupType') )
                } // $scrub_config->{Default}
            )
            && !grep { $_ eq $msg } @{ $session{"Actions"}->{''} ||= [] }
            )
        {
            my $new_value
                = ScrubHTML( Content => $values[0], Permissive => $args{CustomField}->_ContentIsPermissive );
            if ( $values[0] ne $new_value ) {
                my $actions_ref = $session{"Actions"}->{''} ||= [];
                push @{$actions_ref}, $msg;

                RT::Interface::Web::Session::Set(
                    Key    => 'Actions',
                    SubKey => '',
                    Value  => $actions_ref,
                );
                $values[0] = $new_value;
            }
        }
    }

    return @values;
}

=head2 _FilterUserCFValuesOnCreate

On create, user objects can have CFs set from LDAP or other sources.
Clear submitted user custom field form values on create if the custom field
already has a value set on create.

=cut

sub _FilterUserCFValuesOnCreate {
    my %args    = @_;
    my $ARGSRef = $args{'ARGSRef'};
    my $UserObj = $args{'UserObj'};

    my %custom_fields_to_mod = _ParseObjectCustomFieldArgs($ARGSRef);

    foreach my $cf ( keys %{ $custom_fields_to_mod{'RT::User'}{0} } ) {
        my $CustomFieldObj = RT::CustomField->new( $session{'CurrentUser'} );
        $CustomFieldObj->SetContextObject($UserObj);
        $CustomFieldObj->LoadById($cf);
        unless ( $CustomFieldObj->id ) {
            $RT::Logger->warning("Couldn't load custom field #$cf");
            next;
        }

        if ( $UserObj->FirstCustomFieldValue($CustomFieldObj->Id) ) {

            my ($ret, $grouping) = _ValidateConsistentCustomFieldValues($cf,
                    $custom_fields_to_mod{'RT::User'}{0}{$cf});
            my $user_cf_name = GetCustomFieldInputName( CustomField => $CustomFieldObj, Grouping => $grouping );

            delete $ARGSRef->{$user_cf_name} if exists $ARGSRef->{$user_cf_name};
            delete $ARGSRef->{$user_cf_name . "-Magic"} if exists $ARGSRef->{$user_cf_name . "-Magic"};
        }
    }

    return;
}

=head2 ProcessTicketWatchers ( TicketObj => $Ticket, ARGSRef => \%ARGS );

Returns an array of results messages.

=cut

sub ProcessTicketWatchers {
    my %args = (
        TicketObj => undef,
        ARGSRef   => undef,
        @_
    );
    my (@results);

    my $Ticket  = $args{'TicketObj'};
    my $ARGSRef = $args{'ARGSRef'};

    # Munge watchers

    foreach my $key ( keys %$ARGSRef ) {

        # Delete deletable watchers
        if ( $key =~ /^Ticket-DeleteWatcher-Type-(.*)-Principal-(\d+)$/ ) {
            my ( $code, $msg ) = $Ticket->DeleteWatcher(
                PrincipalId => $2,
                Type        => $1
            );
            push @results, $msg;
        }

        # Delete watchers in the simple style demanded by the bulk manipulator
        elsif ( $key =~ /^Delete(Requestor|Cc|AdminCc|RT::CustomRole-\d+)$/ ) {
            my ( $code, $msg ) = $Ticket->DeleteWatcher(
                Email => $ARGSRef->{$key},
                Type  => $1
            );
            push @results, $msg;
        }

        # Clear all watchers in the simple style demanded by the bulk manipulator
        elsif ( $key =~ /^Clear(Requestor|Cc|AdminCc|RT::CustomRole-\d+)$/ ) {
            my ( $role_group, $msg ) = $Ticket->RoleGroup($1);
            if ( $role_group ) {
                my $members = $role_group->MembersObj;
                while (my $group_member = $members->Next) {
                    # In case the member is deleted automatically by scrips,
                    # call HasMember to make sure the member still exists.
                    if ( $role_group->HasMember( $group_member->MemberId ) ) {
                        my ( $code, $msg ) = $Ticket->DeleteWatcher(
                            PrincipalId => $group_member->MemberId,
                            Type        => $1
                        );
                        push @results, $msg;
                    }
                }
            } else {
                RT::Logger->error("Could not load RoleGroup for $1");
                push @results, $msg;
            }
        }

        # Add new watchers by email address
        elsif ( ( $ARGSRef->{$key} || '' ) =~ /^(?:AdminCc|Cc|Requestor|RT::CustomRole-\d+)$/
            and $key =~ /^WatcherTypeEmail(\d*)$/ )
        {

            #They're in this order because otherwise $1 gets clobbered :/
            my ( $code, $msg ) = $Ticket->AddWatcher(
                Type  => $ARGSRef->{$key},
                Email => $ARGSRef->{ "WatcherAddressEmail" . $1 }
            );
            push @results, $msg;
        }

        #Add requestors in the simple style demanded by the bulk manipulator
        elsif ( $key =~ /^Add(Requestor|Cc|AdminCc|RT::CustomRole-\d+)$/ ) {
            my ( $code, $msg ) = $Ticket->AddWatcher(
                Type  => $1,
                Email => $ARGSRef->{$key}
            );
            push @results, $msg;
        }

        # Add new  watchers by owner
        elsif ( $key =~ /^Ticket-AddWatcher-Principal-(\d*)$/ ) {
            my $principal_id = $1;
            my $form         = $ARGSRef->{$key};
            foreach my $value ( ref($form) ? @{$form} : ($form) ) {
                next unless $value =~ /^(?:AdminCc|Cc|Requestor|RT::CustomRole-\d+)$/i;

                my ( $code, $msg ) = $Ticket->AddWatcher(
                    Type        => $value,
                    PrincipalId => $principal_id
                );
                push @results, $msg;
            }
        }
        # Single-user custom roles
        elsif ( $key =~ /^RT::CustomRole-(\d*)$/ ) {
            # clearing the field sets value to nobody
            my $user = $ARGSRef->{$key} || RT->Nobody;

            my ( $code, $msg ) = $Ticket->AddWatcher(
                Type => $key,
                User => $user,
            );
            push @results, $msg;
        }

    }
    return (@results);
}



=head2 ProcessTicketDates ( TicketObj => $Ticket, ARGSRef => \%ARGS );

Returns an array of results messages.

=cut

sub ProcessTicketDates {
    my %args = (
        TicketObj => undef,
        ARGSRef   => undef,
        @_
    );

    my $Ticket  = $args{'TicketObj'};
    my $ARGSRef = $args{'ARGSRef'};

    my (@results);

    # Set date fields
    my @date_fields = qw(
        Told
        Starts
        Started
        Due
    );

    #Run through each field in this list. update the value if apropriate
    foreach my $field (@date_fields) {
        next unless exists $ARGSRef->{ $field . '_Date' };
        my $obj = $field . "Obj";
        my $method = "Set$field";

        if ( $ARGSRef->{ $field . '_Date' } eq '' ) {
            if ( $Ticket->$obj->IsSet ) {
                my ( $code, $msg ) = $Ticket->$method( '1970-01-01 00:00:00' );
                push @results, $msg;
            }
        }
        else {

            my $DateObj = RT::Date->new( $session{'CurrentUser'} );
            $DateObj->Set(
                Format => 'unknown',
                Value  => $ARGSRef->{ $field . '_Date' }
            );

            if ( $DateObj->Unix != $Ticket->$obj()->Unix() )
            {
                my ( $code, $msg ) = $Ticket->$method( $DateObj->ISO );
                push @results, $msg;
            }
        }
    }

    # }}}
    return (@results);
}



=head2 ProcessTicketLinks ( TicketObj => $Ticket, ARGSRef => \%ARGS );

Returns an array of results messages.

=cut

sub ProcessTicketLinks {
    my %args = (
        TicketObj => undef,
        TicketId  => undef,
        ARGSRef   => undef,
        @_
    );

    my $Ticket  = $args{'TicketObj'};
    my $TicketId = $args{'TicketId'} || $Ticket->Id;
    my $ARGSRef = $args{'ARGSRef'};

    my (@results) = ProcessRecordLinks(
        %args, RecordObj => $Ticket, RecordId => $TicketId, ARGSRef => $ARGSRef,
    );

    #Merge if we need to
    my $input = $TicketId .'-MergeInto';
    if ( $ARGSRef->{ $input } ) {
        $ARGSRef->{ $input } =~ s/\s+//g;
        my ( $val, $msg ) = $Ticket->MergeInto( $ARGSRef->{ $input } );
        push @results, $msg;
    }

    return (@results);
}


sub ProcessRecordLinks {
    my %args = (
        RecordObj => undef,
        RecordId  => undef,
        ARGSRef   => undef,
        @_
    );

    my $Record  = $args{'RecordObj'};
    my $RecordId = $args{'RecordId'} || $Record->Id;
    my $ARGSRef = $args{'ARGSRef'};

    my (@results);

    # Delete links that are gone gone gone.
    foreach my $arg ( keys %$ARGSRef ) {
        if ( $arg =~ /DeleteLink-(.*?)-(DependsOn|MemberOf|RefersTo)-(.*)$/ ) {
            my $base   = $1;
            my $type   = $2;
            my $target = $3;

            my ( $val, $msg ) = $Record->DeleteLink(
                Base   => $base,
                Type   => $type,
                Target => $target
            );

            push @results, $msg;

        }

    }

    my @linktypes = qw( DependsOn MemberOf RefersTo );

    foreach my $linktype (@linktypes) {
        my $input = $RecordId .'-'. $linktype;
        if ( $ARGSRef->{ $input } ) {
            $ARGSRef->{ $input } = join( ' ', @{ $ARGSRef->{ $input } } )
                if ref $ARGSRef->{ $input };

            for my $luri ( split( / /, $ARGSRef->{ $input } ) ) {
                next unless $luri;
                $luri =~ s/\s+$//;    # Strip trailing whitespace
                my ( $val, $msg ) = $Record->AddLink(
                    Target => $luri,
                    Type   => $linktype
                );
                push @results, $msg;
            }
        }
        $input = $linktype .'-'. $RecordId;
        if ( $ARGSRef->{ $input } ) {
            $ARGSRef->{ $input } = join( ' ', @{ $ARGSRef->{ $input } } )
                if ref $ARGSRef->{ $input };

            for my $luri ( split( / /, $ARGSRef->{ $input } ) ) {
                next unless $luri;
                my ( $val, $msg ) = $Record->AddLink(
                    Base => $luri,
                    Type => $linktype
                );

                push @results, $msg;
            }
        }
    }

    return (@results);
}

=head2 ProcessLinksForCreate

Takes a hash with a single key, C<ARGSRef>, the value of which is a hashref to
C<%ARGS>.

Converts and returns submitted args in the form of C<new-LINKTYPE> and
C<LINKTYPE-new> into their appropriate directional link types.  For example,
C<new-DependsOn> becomes C<DependsOn> and C<DependsOn-new> becomes
C<DependedOnBy>.  The incoming arg values are split on whitespace and
normalized into arrayrefs before being returned.

Primarily used by object creation pages for transforming incoming form inputs
from F</Elements/EditLinks> into arguments appropriate for individual record
Create methods.

Returns a hashref in scalar context and a hash in list context.

=cut

sub ProcessLinksForCreate {
    my %args = @_;
    my %links;

    foreach my $type ( keys %RT::Link::DIRMAP ) {
        for ([Base => "new-$type"], [Target => "$type-new"]) {
            my ($direction, $key) = @$_;
            my $val = $args{ARGSRef}->{$key};
            next unless defined $val && ( ref $val ? @$val : length $val );

            # The row-based Add-links UI posts one field per row, so repeated link
            # types arrive as an arrayref; the legacy inputs post a space-separated
            # scalar. Normalize both to a flat list of non-empty targets.
            my @values = grep { defined && length } ( ref $val ? @$val : ($val) );
            my @targets = grep { length } map { split ' ', $_ } @values;
            next unless @targets;

            $links{ $RT::Link::DIRMAP{$type}->{$direction} } = \@targets;
        }
    }
    return wantarray ? %links : \%links;
}

=head2 ProcessTransactionSquelching

Takes a hashref of the submitted form arguments, C<%ARGS>.

Returns a hash of squelched addresses.

=cut

sub ProcessTransactionSquelching {
    my $args    = shift;
    my %checked = map { $_ => 1 } grep { defined }
        (    ref $args->{'TxnSendMailTo'} eq "ARRAY"  ? @{$args->{'TxnSendMailTo'}} :
         defined $args->{'TxnSendMailTo'}             ?  ($args->{'TxnSendMailTo'}) :
                                                                             () );
    my %squelched = map { $_ => 1 } grep { not $checked{$_} } split /,/, ($args->{'TxnRecipients'}||'');
    return %squelched;
}

sub ProcessRecordBulkCustomFields {
    my %args = (RecordObj => undef, ARGSRef => {}, @_);

    my $ARGSRef = $args{'ARGSRef'};

    my %data;

    my @results;
    foreach my $key ( keys %$ARGSRef ) {
        next unless $key =~ /^Bulk-(Add|Delete)-CustomField-(\d+)-(.*)$/;
        my ($op, $cfid, $rest) = ($1, $2, $3);
        # ValuesType is for HTML cfs
        next if $rest =~ /(?:-Category|ValuesType)$/;

        my $res = $data{$cfid} ||= {};
        unless (keys %$res) {
            my $cf = RT::CustomField->new( $session{'CurrentUser'} );
            $cf->Load( $cfid );
            next unless $cf->Id;

            $res->{'cf'} = $cf;
        }

        if ( $op eq 'Delete' && $rest eq 'AllValues' ) {
            $res->{'DeleteAll'} = $ARGSRef->{$key};
            next;
        }

        my @values = _NormalizeObjectCustomFieldValue(
            CustomField => $res->{'cf'},
            Value => $ARGSRef->{$key},
            Param => $key,
        );
        next unless @values;
        $res->{$op} = \@values;
    }

    while ( my ($cfid, $data) = each %data ) {
        my $current_values = $args{'RecordObj'}->CustomFieldValues( $cfid );

        # just add one value for fields with single value
        if ( $data->{'Add'} && $data->{'cf'}->MaxValues == 1 ) {
            next if $current_values->HasEntry($data->{Add}[-1]);

            my ( $id, $msg ) = $args{'RecordObj'}->AddCustomFieldValue(
                Field => $cfid,
                Value => $data->{'Add'}[-1],
            );
            push @results, $msg;
            next;
        }

        if ( $data->{'DeleteAll'} ) {
            while ( my $value = $current_values->Next ) {
                my ( $id, $msg ) = $args{'RecordObj'}->DeleteCustomFieldValue(
                    Field   => $cfid,
                    ValueId => $value->id,
                );
                push @results, $msg;
            }
        }
        foreach my $value ( @{ $data->{'Delete'} || [] } ) {
            my $entry = $current_values->HasEntry($value);
            next unless $entry;

            my ( $id, $msg ) = $args{'RecordObj'}->DeleteCustomFieldValue(
                Field   => $cfid,
                ValueId => $entry->id,
            );
            push @results, $msg;
        }
        foreach my $value ( @{ $data->{'Add'} || [] } ) {
            next if $current_values->HasEntry($value);

            next if $args{'RecordObj'}->CustomFieldValueIsEmpty(
                Field => $cfid,
                Value => $value,
            );

            my ( $id, $msg ) = $args{'RecordObj'}->AddCustomFieldValue(
                Field => $cfid,
                Value => $value
            );
            push @results, $msg;
        }
    }
    return @results;
}

=head2 _UploadedFile ( $arg );

Takes a CGI parameter name; if a file is uploaded under that name,
return a hash reference suitable for AddCustomFieldValue's use:
C<( Value => $filename, LargeContent => $content, ContentType => $type )>.

Returns C<undef> if no files were uploaded in the C<$arg> field.

=cut

sub _UploadedFile {
    my $arg         = shift;
    my $cgi_object  = $m->cgi_object;
    my $fh          = $cgi_object->upload($arg) or return undef;
    my $upload_info = $cgi_object->uploadInfo($fh);

    my $filename = Encode::decode( "UTF-8", "$fh" );
    $filename =~ s#^.*[\\/]##;
    binmode($fh);
    my $content = do { local $/; scalar <$fh>; };
    seek($fh, 0, 0);

    return {
        Value        => $filename,
        LargeContent => $content,
        ContentType  => $upload_info->{'Content-Type'},
    };
}

sub GetColumnMapEntry {
    my %args = ( Map => {}, Name => '', Attribute => undef, @_ );

    # deal with the simplest thing first
    if ( $args{'Map'}{ $args{'Name'} } ) {
        return $args{'Map'}{ $args{'Name'} }{ $args{'Attribute'} };
    }

    # complex things
    elsif ( my ( $mainkey, $subkey ) = $args{'Name'} =~ /^(.*?)\.(.+)$/ ) {
        $subkey =~ s/^\{(.*)\}/$1/ unless $mainkey eq 'CustomRole';
        return undef unless $args{'Map'}->{$mainkey};
        return $args{'Map'}{$mainkey}{ $args{'Attribute'} }
            unless ref $args{'Map'}{$mainkey}{ $args{'Attribute'} } eq 'CODE';

        return sub { $args{'Map'}{$mainkey}{ $args{'Attribute'} }->( @_, $subkey ) };
    }
    return undef;
}

sub ProcessColumnMapValue {
    my $value = shift;
    my %args = ( Arguments => [], Escape => 1, @_ );

    if ( ref $value ) {
        if ( UNIVERSAL::isa( $value, 'CODE' ) ) {
            my @tmp;
            eval { @tmp = $value->( @{ $args{'Arguments'} } ); };
            if ( $@ ) {
                # Looks like the object $value doesn't have the requested method
                return ProcessColumnMapValue( loc("Invalid column") );
            }
            return ProcessColumnMapValue( ( @tmp > 1 ? \@tmp : $tmp[0] ), %args );
        } elsif ( UNIVERSAL::isa( $value, 'ARRAY' ) ) {
            return join '', map ProcessColumnMapValue( $_, %args ), @$value;
        } elsif ( UNIVERSAL::isa( $value, 'SCALAR' ) ) {
            return $$value;
        }
    } else {
        if ($args{'Escape'}) {
            $value = $m->interp->apply_escapes( $value, 'h' );
            $value =~ s/\n/<br>/g if defined $value;
        }
        return $value;
    }
}

=head2 CollectionColumnClass ATTRIBUTE

Returns the CSS class that marks a collection table column showing
ATTRIBUTE, a column's field such as C<Subject> or
C<CustomField.{Serial Number}>, or an empty string for a column with
no field. The class is ATTRIBUTE lowercased with anything other than
letters and digits turned into dashes, after C<rt-collection-column->:
C<rt-collection-column-subject>, C<rt-collection-column-customfield-serial-number>.

=cut

sub CollectionColumnClass {
    my $attribute = shift // '';
    ( my $name = lc $attribute ) =~ s/[^a-z0-9]+/-/g;
    $name =~ s/^-+|-+$//g;
    return length $name ? "rt-collection-column-$name" : '';
}

sub ProcessQuickCreate {
    my %params = @_;
    my %ARGS = %{ $params{ARGSRef} };
    my $path = $params{Path};
    my @results;

    if ( $ARGS{'QuickCreate'} && $path ) {
        # $path is no longer needed starting in RT 6 because we use htmx to process
        # without a page load. If $path is passed, it is from one of the legacy
        # locations.
        # In 6.2, remove the ProcessQuickCreate call from index.html and Render.html.
        RT->Deprecated( Message => 'Calling ProcessQuickCreate from index.html or Render.html is deprecated', Instead => '/Helpers/QuickCreate', Remove => '6.2' );
    }

    if ( $ARGS{'QuickCreate'} ) {
        my $QueueObj = RT::Queue->new($session{'CurrentUser'});
        $QueueObj->Load($ARGS{Queue}) or Abort(loc("Queue could not be loaded."));

        my $CFs = $QueueObj->TicketCustomFields;

        my ($ValidCFs, @msg) = $m->comp(
            '/Elements/ValidateCustomFields',
            CustomFields        => $CFs,
            ARGSRef             => \%ARGS,
            ValidateUnsubmitted => 1,
        );

        my $created;
        if ( $ValidCFs ) {
            my ($t, $msg) = CreateTicket( %ARGS );
            push @results, $msg;

            if ( $t && $t->Id ) {
                $created = 1;
                if ( RT->Config->Get('DisplayTicketAfterQuickCreate', $session{'CurrentUser'}) ) {
                    MaybeRedirectForResults(
                        Actions   => \@results,
                        Path      => '/Ticket/Display.html',
                        Arguments => { id => $t->Id },
                    );
                }
            }
        }
        else {
            push @results, loc("Can't quickly create ticket in queue [_1] because custom fields are required.  Please finish by using the normal ticket creation page.", $QueueObj->Name);
            push @results, @msg;

            MaybeRedirectForResults(
                Actions     => \@results,
                Path        => "/Ticket/Create.html",
                Arguments   => \%ARGS,
            );
        }

        # Stash submitted args so they can be re-displayed on the form and the user
        # can update to resolve the error.
        unless ( $created ) {
            RT::Interface::Web::Session::Set(
                Key   => 'QuickCreate',
                Value => \%ARGS,
            );
        }
    }

    return @results;
}

=head2 GetPrincipalsMap OBJECT, CATEGORIES

Returns an array suitable for passing to /Admin/Elements/EditRights with the
principal collections mapped from the categories given.

The return value is an array of arrays, where the inner arrays are like:

    [ 'Category name' => $CollectionObj => 'DisplayColumn' => 1 ]

The last value is a boolean determining if the value of DisplayColumn
should be loc()-ed before display.

=cut

sub GetPrincipalsMap {
    my $object = shift;
    my @map;
    for (@_) {
        if (/System/) {
            my $system = RT::Groups->new($session{'CurrentUser'});
            $system->LimitToSystemInternalGroups();
            $system->OrderBy( FIELD => 'Name', ORDER => 'ASC' );
            push @map, [
                'System' => $system,    # loc_left_pair
                'Name'   => 1,
            ];
        }
        elsif (/Groups/) {
            my $groups = RT::Groups->new($session{'CurrentUser'});
            $groups->LimitToUserDefinedGroups();
            $groups->OrderBy( FIELD => 'Name', ORDER => 'ASC' );

            # Only show groups who have rights granted on this object
            $groups->WithGroupRight(
                Right   => '',
                Object  => $object,
                IncludeSystemRights => 0,
                IncludeSubgroupMembers => 0,
            );

            push @map, [
                'User Groups' => $groups,   # loc_left_pair
                'Label'       => 0
            ];
        }
        elsif (/Roles/) {
            my $roles = RT::Groups->new($session{'CurrentUser'});

            if ($object->isa("RT::CustomField")) {
                # If we're a custom field, show the global roles for our LookupType.
                my $class = $object->RecordClassFromLookupType;
                if ($class and $class->DOES("RT::Record::Role::Roles")) {
                    $roles->LimitToRolesForObject(RT->System);
                    $roles->Limit(
                        FIELD         => "Name",
                        FUNCTION      => 'LOWER(?)',
                        OPERATOR      => "IN",
                        VALUE         => [ map {lc $_} $class->Roles ],
                        CASESENSITIVE => 1,
                    );
                } else {
                    # No roles to show; so show nothing
                    undef $roles;
                }
            } else {
                $roles->LimitToRolesForObject($object);
            }

            if ($roles) {
                $roles->OrderBy( FIELD => 'Name', ORDER => 'ASC' );
                push @map, [
                    'Roles' => $roles,  # loc_left_pair
                    'Label' => 0
                ];
            }
        }
        elsif (/Users/) {
            my $Users = RT->PrivilegedUsers->UserMembersObj();
            $Users->OrderBy( FIELD => 'Name', ORDER => 'ASC' );

            # Only show users who have rights granted on this object
            my $group_members = $Users->WhoHaveGroupRight(
                Right   => '',
                Object  => $object,
                IncludeSystemRights => 0,
                IncludeSubgroupMembers => 0,
            );

            # Limit to UserEquiv groups
            my $groups = $Users->Join(
                ALIAS1 => $group_members,
                FIELD1 => 'GroupId',
                TABLE2 => 'Groups',
                FIELD2 => 'id',
            );
            $Users->Limit( ALIAS => $groups, FIELD => 'Domain', VALUE => 'ACLEquivalence', CASESENSITIVE => 0 );
            $Users->Limit( ALIAS => $groups, FIELD => 'Name', VALUE => 'UserEquiv', CASESENSITIVE => 0 );

            push @map, [
                'Users' => $Users,  # loc_left_pair
                'Format' => 0
            ];
        }
    }
    return @map;
}

sub LoadCatalog {
    my $id = shift
        or Abort(loc("No catalog specified."));

    my $catalog = RT::Catalog->new( $session{CurrentUser} );
    $catalog->Load($id);

    Abort(loc("Unable to find catalog [_1]", $id))
        unless $catalog->id;

    Abort(loc("You don't have permission to view this catalog."))
        unless $catalog->CurrentUserCanSee;

    return $catalog;
}

sub LoadAsset {
    my $id = shift
        or Abort(loc("No asset ID specified."));

    my $asset = RT::Asset->new( $session{CurrentUser} );
    $asset->Load($id);

    Abort(loc("Unable to find asset #[_1]", $id))
        unless $asset->id;

    Abort(loc("You don't have permission to view this asset."))
        unless $asset->CurrentUserCanSee;

    return $asset;
}

sub ProcessAssetRoleMembers {
    my $object = shift;
    my %ARGS   = (@_);
    my @results;

    for my $arg (keys %ARGS) {
        if ($arg =~ /^Add(User|Group)RoleMember$/) {
            next unless $ARGS{$arg} and $ARGS{"$arg-Role"};

            my ($ok, $msg) = $object->AddRoleMember(
                Type => $ARGS{"$arg-Role"},
                $1   => $ARGS{$arg},
            );
            push @results, $msg;
        }
        elsif ($arg =~ /^SetRoleMember-(.+)$/) {
            my $role = $1;
            my $group = $object->RoleGroup($role);
            if ( !$group->id ) {
                $group = $object->_CreateRoleGroup($role);
            }
            next unless $group->id and $group->SingleMemberRoleGroup;
            my $original_user = $group->UserMembersObj->First || RT->Nobody;
            $ARGS{$arg} ||= 'Nobody';
            next if $ARGS{$arg} eq $original_user->Name;
            my ($ok, $msg) = $object->AddRoleMember(
                Type => $role,
                User => $ARGS{$arg},
            );
            push @results, $msg;
        }
        elsif ($arg =~ /^(Add|Remove)RoleMember-(.+)$/) {
            my $role = $2;
            my $method = $1 eq 'Add'? 'AddRoleMember' : 'DeleteRoleMember';

            my $is = 'User';
            if ( ($ARGS{"$arg-Type"}||'') =~ /^(User|Group)$/ ) {
                $is = $1;
            }

            my @members = ( ref( $ARGS{$arg} ) eq 'ARRAY' ) ? ( @{ $ARGS{$arg} } ) : ( $ARGS{$arg} );
            foreach my $member (@members) {
                my ( $ok, $msg ) = $object->$method(
                    Type => $role,
                    (   $member =~ /\D/
                        ? ( $is => $member )
                        : ( PrincipalId => $member )
                    ),
                );
                push @results, $msg;
            }
        }
        elsif ($arg =~ /^RemoveAllRoleMembers-(.+)$/) {
            my $role = $1;
            my $group = $object->RoleGroup($role);
            next unless $group->id;

            my $gms = $group->MembersObj;
            while ( my $gm = $gms->Next ) {
                my ($ok, $msg) = $object->DeleteRoleMember(
                    Type        => $role,
                    PrincipalId => $gm->MemberId,
                );
                push @results, $msg;
            }
        }
    }
    return @results;
}


# If provided a catalog, load it and return the object.
# If no catalog is passed, load the first active catalog.

sub LoadDefaultCatalog {
    my $catalog = shift;
    my $catalog_obj = RT::Catalog->new($session{CurrentUser});

    if ( $catalog ){
        $catalog_obj->Load($catalog);
        RT::Logger->error("Unable to load catalog: " . $catalog)
            unless $catalog_obj->Id;
    }
    elsif ( $session{'DefaultCatalog'} ){
        $catalog_obj->Load($session{'DefaultCatalog'});
        RT::Logger->error("Unable to load remembered catalog: " .
                          $session{'DefaultCatalog'})
            unless $catalog_obj->Id;
    }
    elsif ( RT->Config->Get("DefaultCatalog") ){
        $catalog_obj->Load( RT->Config->Get("DefaultCatalog") );
        RT::Logger->error("Unable to load default catalog: "
                          . RT->Config->Get("DefaultCatalog"))
            unless $catalog_obj->Id;
    }
    else {
        # If no catalog, default to the first active catalog
        my $catalogs = RT::Catalogs->new($session{CurrentUser});
        $catalogs->UnLimit;
        my $candidate = $catalogs->First;
        $catalog_obj = $candidate if $candidate;
        RT::Logger->error("No active catalogs.")
            unless $catalog_obj and $catalog_obj->Id;
    }

    return $catalog_obj;
}

sub ProcessAssetsSearchArguments {
    my %args = (
        Catalog => undef,
        Assets => undef,
        ARGSRef => undef,
        @_
    );
    my $ARGSRef = $args{'ARGSRef'};

    my @PassArguments;

    if ($ARGSRef->{q}) {
        if ($ARGSRef->{q} =~ /^\d+$/) {
            my $asset = RT::Asset->new( $session{CurrentUser} );
            $asset->Load( $ARGSRef->{q} );
            RT::Interface::Web::Redirect(
                RT->Config->Get('WebURL')."Asset/Display.html?id=".$ARGSRef->{q}
            ) if $asset->id;
        }
        $args{'Assets'}->SimpleSearch( Term => $ARGSRef->{q}, Catalog => $args{Catalog} );
        push @PassArguments, "q";
    } elsif ( $ARGSRef->{'SearchAssets'} ){
        for my $key (keys %$ARGSRef) {
            my $value = ref $ARGSRef->{$key} ? $ARGSRef->{$key}[0] : $ARGSRef->{$key};
            next unless defined $value and length $value;

            my $orig_key = $key;
            my $negative = ($key =~ s/^!// ? 1 : 0);
            if ($key =~ /^(Name|Description)$/) {
                $args{'Assets'}->Limit(
                    FIELD => $key,
                    OPERATOR => ($negative ? 'NOT LIKE' : 'LIKE'),
                    VALUE => $value,
                    ENTRYAGGREGATOR => "AND",
                );
            } elsif ($key eq 'Catalog') {
                $args{'Assets'}->LimitCatalog(
                    OPERATOR => ($negative ? '!=' : '='),
                    VALUE => $value,
                    ENTRYAGGREGATOR => "AND",
                );
            } elsif ($key eq 'Status') {
                $args{'Assets'}->Limit(
                    FIELD => $key,
                    OPERATOR => ($negative ? '!=' : '='),
                    VALUE => $value,
                    ENTRYAGGREGATOR => "AND",
                );
            } elsif ($key =~ /^Role\.(.+)/) {
                my $role = $1;
                $args{'Assets'}->RoleLimit(
                    TYPE      => $role,
                    FIELD     => $_,
                    OPERATOR  => ($negative ? '!=' : '='),
                    VALUE     => $value,
                    SUBCLAUSE => $role,
                    ENTRYAGGREGATOR => ($negative ? "AND" : "OR"),
                    CASESENSITIVE   => 0,
                ) for qw/EmailAddress Name/;
            } elsif ($key =~ /^CF\.\{(.+?)\}$/ or $key =~ /^CF\.(.*)/) {
                my $cf = RT::Asset->new( $session{CurrentUser} )
                  ->LoadCustomFieldByIdentifier( $1 );
                next unless $cf->id;
                if ( $value eq 'NULL' ) {
                    $args{'Assets'}->LimitCustomField(
                        CUSTOMFIELD => $cf->Id,
                        OPERATOR    => ($negative ? "IS NOT" : "IS"),
                        VALUE       => 'NULL',
                        QUOTEVALUE  => 0,
                        ENTRYAGGREGATOR => "AND",
                    );
                } else {
                    $args{'Assets'}->LimitCustomField(
                        CUSTOMFIELD => $cf->Id,
                        OPERATOR    => ($negative ? "NOT LIKE" : "LIKE"),
                        VALUE       => $value,
                        ENTRYAGGREGATOR => "AND",
                    );
                }
            }
            else {
                next;
            }
            push @PassArguments, $orig_key;
        }
        push @PassArguments, 'SearchAssets';
    }

    if ( !$ARGSRef->{Format} ) {
        my $Format = RT->Config->Get('AssetSimpleSearchFormat');
        $Format = $Format->{$args{'Catalog'}->id}
            || $Format->{$args{'Catalog'}->Name}
            || $Format->{''} if ref $Format;
        $ARGSRef->{Format} = $Format || q[
            '<b><a href="__WebPath__/Asset/Display.html?id=__id__">__id__</a></b>/TITLE:#',
            '<b><a href="__WebPath__/Asset/Display.html?id=__id__">__Name__</a></b>/TITLE:Name',
            Description,
            Status,
        ];
    }

    $ARGSRef->{OrderBy} ||= 'id';

    push @PassArguments, qw/OrderBy Order Page Format/;

    return (
        OrderBy         => 'id',
        Order           => 'ASC',
        Rows            => 50,
        (map { $_ => $ARGSRef->{$_} } grep { defined $ARGSRef->{$_} } @PassArguments),
        PassArguments   => \@PassArguments,
    );
}

=head3 SetObjectSessionCache

Convenience method to stash per-user query results in the user session. This is used
for rights-intensive queries that change infrequently, such as generating the list of
queues a user has access to.

The method handles populating the session cache and clearing it based on CacheNeedsUpdate.
It returns the cache key so callers can use $session directly after it has been created
or updated.

Parameters:

=over

=item * ObjectType, required, the object for which to fetch values

=item * CheckRight, the right to check for the current user in the query

=item * ShowAll, boolean, ignores the rights check

=item * Default, for dropdowns, a default selected value

=item * CacheNeedsUpdate, date indicating when an update happened requiring a cache clear

=item * Exclude, hashref ({ Name => 1 }) of object Names to exclude from the cache

=back

=cut

sub SetObjectSessionCache {
    my %args = (
        CheckRight => undef,
        ShowAll => 1,
        Default => 0,
        CacheNeedsUpdate => undef,
        Exclude => undef,
        @_ );

    my $ObjectType = $args{'ObjectType'};
    $ObjectType = "RT::$ObjectType" unless $ObjectType =~ /::/;
    my $CheckRight = $args{'CheckRight'};
    my $ShowAll = $args{'ShowAll'};
    my $CacheNeedsUpdate = $args{'CacheNeedsUpdate'};

    my $cache_key = GetObjectSessionCacheKey( ObjectType => $ObjectType,
        CheckRight => $CheckRight, ShowAll => $ShowAll );

    if ( defined $session{$cache_key} && !$session{$cache_key}{id} ) {
        RT::Interface::Web::Session::Delete(
            Key => $cache_key,
        );
    }

    if ( defined $session{$cache_key}
         && ref $session{$cache_key} eq 'ARRAY') {
         RT::Interface::Web::Session::Delete(
             Key => $cache_key,
         );
    }
    if ( defined $session{$cache_key} && defined $CacheNeedsUpdate &&
        $session{$cache_key}{lastupdated} <= $CacheNeedsUpdate ) {
        RT::Interface::Web::Session::Delete(
            Key => $cache_key,
        );
    }

    if ( not defined $session{$cache_key} ) {
        my $collection = "${ObjectType}s"->new($session{'CurrentUser'});
        $collection->UnLimit;

        $HTML::Mason::Commands::m->callback( CallbackName => 'ModifyCollection',
            CallbackPage => '/Elements/Quicksearch',
            ARGSRef => \%args, Collection => $collection, ObjectType => $ObjectType );

        RT::Interface::Web::Session::Delete(
            Key => $cache_key,
        );

        my %ids;
        while (my $object = $collection->Next) {
            if ($ShowAll
                or not $CheckRight
                or $session{CurrentUser}->HasRight( Object => $object, Right => $CheckRight ))
            {
                next if $args{'Exclude'} and exists $args{'Exclude'}->{$object->Name};
                my $item = {
                    Id          => $object->Id,
                    Name        => $object->Name,
                    Description => $object->_Accessible("Description" => "read") ? $object->Description : undef,
                    Lifecycle   => $object->_Accessible("Lifecycle" => "read") ? $object->Lifecycle : undef,
                };
                $HTML::Mason::Commands::m->callback(
                    Object       => $object,
                    ObjectItem   => $item,
                    ARGSRef      => \%args,
                    CallbackName => 'ModifyObjectItem',
                    CallbackPage => '/Elements/SelectObject',
                );
                push @{$ids{objects}}, $item;
                $ids{id}{ $object->id } = 1;
            }
        }

        $ids{'lastupdated'} = Time::HiRes::time();

        RT::Interface::Web::Session::Set(
            Key   => $cache_key,
            Value => \%ids,
        );

    }

    return $cache_key;
}

sub GetObjectSessionCacheKey {
    my %args = (
        CurrentUser => undef,
        ObjectType => '',
        CheckRight => '',
        ShowAll => 1,
        @_ );

    my $cache_key = join "---", "SelectObject",
        $args{'ObjectType'},
        $session{'CurrentUser'}->Id,
        $args{'CheckRight'},
        $args{'ShowAll'};

    return $cache_key;
}

=head2 ScrubHTML Content => CONTENT, Permissive => 1|0, Restrictive => 1|0, SkipStructureCheck => 1|0

Removes unsafe and undesired HTML from the passed content

=cut

# The scrubber loads its rules in the constructor and some RT
# config options can change the rules. If config is changed,
# this flag tells us to reload the state-ful scrubber.

our $ReloadScrubber;

sub ScrubHTML {
    my %args = @_ % 2 ? ( Content => @_ ) : @_;

    state $scrubber = RT::Interface::Web::Scrubber->new;
    state $permissive_scrubber = RT::Interface::Web::Scrubber::Permissive->new;
    state $restrictive_scrubber = RT::Interface::Web::Scrubber::Restrictive->new;

    if ( $HTML::Mason::Commands::ReloadScrubber ) {
        $scrubber = RT::Interface::Web::Scrubber->new;
        $permissive_scrubber = RT::Interface::Web::Scrubber::Permissive->new;
        $restrictive_scrubber = RT::Interface::Web::Scrubber::Restrictive->new;
        $HTML::Mason::Commands::ReloadScrubber = 0;
    }

    return ( $args{Restrictive} ? $restrictive_scrubber : ( $args{Permissive} ? $permissive_scrubber : $scrubber ) )
        ->scrub( $args{Content}, $args{SkipStructureCheck} );

}

=head2 JSON

Redispatches to L<RT::Interface::Web/EncodeJSON>

=cut

sub JSON {
    RT::Interface::Web::EncodeJSON(@_);
}

sub CSSClass {
    my $value = shift;
    return '' unless defined $value;
    $value =~ s/[^A-Za-z0-9_-]/_/g;
    return $value;
}

=head2 ContrastTextColor

Takes a hex color string (e.g. C<#1976d2>) and returns C<#fff> or
C<#000>, whichever provides better contrast against the given
background color per WCAG relative luminance guidelines.

Returns C<#000> if the input is not a valid hex color.

=cut

sub ContrastTextColor {
    my $hex = shift;
    return '#000' unless $hex && $hex =~ /^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$/;

    $hex =~ s/^#//;
    if ( length($hex) == 3 ) {
        $hex = join '', map { $_ . $_ } split //, $hex;
    }

    my @rgb = map { hex($_) / 255 } ( $hex =~ /../g );

    # Convert sRGB to linear RGB
    my @linear = map {
        $_ <= 0.03928 ? $_ / 12.92 : ( ( $_ + 0.055 ) / 1.055 )**2.4
    } @rgb;

    # WCAG relative luminance
    my $L = 0.2126 * $linear[0] + 0.7152 * $linear[1] + 0.0722 * $linear[2];

    # Compare contrast ratios: white (L=1) vs black (L=0)
    my $white_contrast = 1.05 / ( $L + 0.05 );
    my $black_contrast = ( $L + 0.05 ) / 0.05;

    return $white_contrast >= $black_contrast ? '#fff' : '#000';
}

sub GetCustomFieldInputName {
    RT::Interface::Web::GetCustomFieldInputName(@_);
}

sub GetCustomFieldInputNamePrefix {
    RT::Interface::Web::GetCustomFieldInputNamePrefix(@_);
}

=head2  LoadTransaction id

Takes a transaction id as its only variable. if it's handed an array, it takes
the first value.

Returns an RT::Transaction object as the current user.

=cut

sub LoadTransaction {
    my $id = shift;

    if ( ref($id) eq "ARRAY" ) {
        $id = $id->[0];
    }

    unless ($id) {
        Abort( loc('No transaction specified'), Code => HTTP::Status::HTTP_BAD_REQUEST );
    }

    my $Transaction = RT::Transaction->new( $session{'CurrentUser'} );
    $Transaction->Load($id);
    unless ( $Transaction->id ) {
        Abort( loc( 'Could not load transaction #[_1]', $id ), Code => HTTP::Status::HTTP_NOT_FOUND );
    }
    return $Transaction;
}

=head2 GetDefaultQueue( IncludeFirst => 1 )

Processes global and user-level configuration options to find the default
queue for the current user.

Optionally pass IncludeFirst to pass the first available queue if
no default is found based on configuration.

Returns the ID of the default queue, if found, or undef.

=cut

sub GetDefaultQueue {
    my $queue;
    my %args = (
        IncludeFirst => 0,
        @_ );
    my $queue_obj = RT::Queue->new( $session{'CurrentUser'} );

    # RememberDefaultQueue tracks the last queue used by this user, if set.
    if ( $session{'DefaultQueue'} && RT->Config->Get( "RememberDefaultQueue", $session{'CurrentUser'} ) ) {
        $queue = $session{'DefaultQueue'};

        # Confirm the user can see and load the queue
        $queue_obj->Load($queue);
    }

    # Need to check Name here rather than Id to confirm SeeQueue rights.
    # This aligns with the evaluation in the final return line.

    # Check for a personal user preference
    if ( !defined $queue_obj->Name || $queue_obj->Disabled ) {
        $queue = RT->Config->Get( "DefaultQueue", $session{'CurrentUser'} );

        if ( $queue ) {
            # Confirm the user can see and load the queue
            $queue_obj->Load($queue);
        }
    }

    # Check for global system-level setting
    if ( !defined $queue_obj->Name || $queue_obj->Disabled ) {
        $queue = RT->Config->Get( "DefaultQueue" );

        if ( $queue ) {
            # Confirm the user can see and load the queue
            $queue_obj->Load($queue);
        }
    }

    if ( !defined $queue_obj->Name || $queue_obj->Disabled ) {
        if ( $args{'IncludeFirst'} ) {
            # pick first in list in normal order unless queue provided from form/url/defaults
            my $cache_key = SetObjectSessionCache(
                ObjectType       => 'Queue',
                CheckRight       => 'CreateTicket',
                CacheNeedsUpdate => RT->System->QueueCacheNeedsUpdate,
                ShowAll          => 0,
            );

            my $first_queue = $session{$cache_key}{objects}[0]->{Id} if $session{$cache_key}{objects}[0];
            $queue_obj->Load($first_queue);
        }
    }

    return ($queue_obj && defined $queue_obj->Name && !$queue_obj->Disabled) ? $queue_obj->Id : undef;
}

=head2 ListOfReports

Returns the list of reports registered with RT. Alias for
L<RT::Interface::Web::ReportsRegistry|Reports>.

=cut

sub ListOfReports {
    return RT::Interface::Web::ReportsRegistry->Reports();
}

=head2 ProcessCustomDateRanges ARGSRef => ARGSREF, UserPreference => 0|1

For system database configuration, it adds corresponding arguments to the
passed ARGSRef, and the following code on EditConfig.html page will do the
real update job.

For user preference, it updates attributes accordingly.

Returns an array of results messages.

=cut

sub ProcessCustomDateRanges {
    my %args = (
        ARGSRef        => undef,
        UserPreference => 0,
        @_
    );
    my $args_ref = $args{ARGSRef};

    my ( $config, $content );
    if ( $args{UserPreference} ) {
        $config = { 'RT::Ticket' => { RT::Ticket->CustomDateRanges( ExcludeUser => $session{CurrentUser}->Id ) } };
        $content = $session{CurrentUser}->Preferences('CustomDateRanges');

        # SetPreferences also checks rights, we short-circuit to avoid
        # returning misleading messages.

        return ( 0, loc("No permission to set preferences") )
            unless $session{CurrentUser}->CurrentUserCanModify('Preferences');
    }
    else {
        $config = RT->Config->Get('CustomDateRanges');
        my $db_config = RT::Configuration->new( $session{CurrentUser} );
        $db_config->LoadByCols( Name => 'CustomDateRangesUI', Disabled => 0 );
        $content = $db_config->_DeserializeContent( $db_config->Content ) if $db_config->id;
    }

    my @results;
    my %label = (
        from          => 'From',                   # loc
        to            => 'To',                     # loc
        from_fallback => 'From Value if Unset',    # loc
        to_fallback   => 'To Value if Unset',      # loc
    );

    my $need_save;
    if ($content) {
        my @current_names = sort keys %{ $content->{'RT::Ticket'} };
        for my $id ( 0 .. $#current_names ) {
            my $current_name = $current_names[$id];
            my $spec         = $content->{'RT::Ticket'}{$current_name};
            my $name         = $args_ref->{"$id-name"};

            if ( $args_ref->{"$id-Delete"} ) {
                delete $content->{'RT::Ticket'}{$current_name};
                push @results, loc( 'Deleted [_1]', $current_name );
                $need_save ||= 1;
                next;
            }

            if ( $config && $config->{'RT::Ticket'}{$name} ) {
                push @results, loc( "[_1] already exists", $name );
                next;
            }

            my $updated;
            for my $field (qw/from from_fallback to to_fallback/) {
                next if ( $spec->{$field} // '' ) eq $args_ref->{"$id-$field"};
                if ((   $args_ref->{"$id-$field"}
                        && RT::Ticket->_ParseCustomDateRangeSpec( $name, join ' - ', 'now', $args_ref->{"$id-$field"} )
                    )
                    || ( !$args_ref->{"$id-$field"} && $field =~ /fallback/ )
                   )
                {
                    $spec->{$field} = $args_ref->{"$id-$field"};
                    $updated ||= 1;
                }
                else {
                    push @results, loc( 'Invalid [_1] for [_2]', loc( $label{$field} ), $name );
                    next;
                }
            }

            if ( $spec->{business_time} ne $args_ref->{"$id-business_time"} ) {
                $spec->{business_time} = $args_ref->{"$id-business_time"};
                $updated ||= 1;
            }

            $content->{'RT::Ticket'}{$name} = $spec;
            if ( $name ne $current_name ) {
                delete $content->{'RT::Ticket'}{$current_name};
                $updated ||= 1;
            }

            if ($updated) {
                push @results, loc( 'Updated [_1]', $name );
                $need_save ||= 1;
            }
        }
    }

    if ( $args_ref->{name} ) {
        for my $field (qw/from from_fallback to to_fallback business_time/) {
            $args_ref->{$field} = [ $args_ref->{$field} ] unless ref $args_ref->{$field};
        }

        my $i = 0;
        for my $name ( @{ $args_ref->{name} } ) {
            if ($name) {
                if ( $config && $config->{'RT::Ticket'}{$name} || $content && $content->{'RT::Ticket'}{$name} ) {
                    push @results, loc( "[_1] already exists", $name );
                    $i++;
                    next;
                }
            }
            else {
                $i++;
                next;
            }

            my $spec = { business_time => $args_ref->{business_time}[$i] };
            for my $field (qw/from from_fallback to to_fallback/) {
                if ((   $args_ref->{$field}[$i]
                        && RT::Ticket->_ParseCustomDateRangeSpec( $name, join ' - ', 'now', $args_ref->{$field}[$i] )
                    )
                    || ( !$args_ref->{$field}[$i] && $field =~ /fallback/ )
                   )
                {
                    $spec->{$field} = $args_ref->{$field}[$i];
                }
                else {
                    push @results, loc( 'Invalid [_1] for [_2]', loc($field), $name );
                    $i++;
                    next;
                }
            }

            $content->{'RT::Ticket'}{$name} = $spec;
            push @results, loc( 'Created [_1]', $name );
            $need_save ||= 1;
            $i++;
        }
    }

    if ($need_save) {
        if ( $args{UserPreference} ) {
            my ( $ret, $msg );
            if ( keys %{$content->{'RT::Ticket'}} ) {
                ( $ret, $msg ) = $session{CurrentUser}->SetPreferences( 'CustomDateRanges', $content );
            }
            else {
                ( $ret, $msg ) = $session{CurrentUser}->DeletePreferences( 'CustomDateRanges' );
            }

            unless ($ret) {
                RT->Logger->error($msg);
                push @results, $msg;
            }
        }
        else {
            $args_ref->{'CustomDateRangesUI-Current'} = ''; # EditConfig.html needs this to update CustomDateRangesUI
            $args_ref->{CustomDateRangesUI} = $content;
        }
    }
    return @results;
}

=head2 ProcessAuthToken ARGSRef => ARGSREF

Returns an array of results messages.

=cut

sub ProcessAuthToken {
    my %args = (
        ARGSRef => undef,
        @_
    );
    my $args_ref = $args{ARGSRef};

    my @results;
    my $token = RT::AuthToken->new( $session{CurrentUser} );

    if ( $args_ref->{Create} ) {

        # Don't require password for systems with some form of federated auth
        # or if configured to not require a password
        my %res = $session{'CurrentUser'}->CurrentUserRequireToSetPassword();
        my $require_password = 1;
        if ( RT->Config->Get('DisablePasswordForAuthToken') or not $res{'CanSet'}) {
            $require_password = 0;
        }

        if ( !length( $args_ref->{Description} ) ) {
            push @results, loc("Description cannot be blank.");
        }
        elsif ( $require_password && !length( $args_ref->{Password} ) ) {
            push @results, loc("Please enter your current password.");
        }
        elsif ( $require_password && !$session{CurrentUser}->IsPassword( $args_ref->{Password} ) ) {
            push @results, loc("Please enter your current password correctly.");
        }
        else {
            my $expires;
            if ( defined $args_ref->{'Expires'} and $args_ref->{'Expires'} =~ /\S/ ) {
                $expires = RT::Date->new( $session{CurrentUser} );
                $expires->Set( Format => 'unknown', Value => $args_ref->{'Expires'} );
            }
            my ( $ok, $msg, $auth_string ) = $token->Create(
                Owner       => $args_ref->{Owner},
                Description => $args_ref->{Description},
                $expires ? ( Expires => $expires->ISO ) : (),
            );
            if ($ok) {
                push @results, $msg;
                push @results,
                    loc(
                        '"[_1]" is your new authentication token. Treat it carefully like a password. Please save it now because you cannot access it again.',
                        $auth_string
                    );
            }
            else {
                push @results, loc('Unable to create a new authentication token. Contact your RT administrator.');
                RT->Logger->error('Unable to create authentication token: ' . $msg);
            }
        }
    }
    elsif ( $args_ref->{Update} || $args_ref->{Revoke} ) {

        $token->Load( $args_ref->{Token} );
        if ( $token->Id ) {
            if ( $args_ref->{Update} ) {
                if ( length( $args_ref->{Description} ) ) {
                    if ( $args_ref->{Description} ne $token->Description ) {
                        my ( $ok, $msg ) = $token->SetDescription( $args_ref->{Description} );
                        push @results, $msg;
                    }
                }
                else {
                    push @results, loc("Description cannot be blank.");
                }
            }
            elsif ( $args_ref->{Revoke} ) {
                my ( $ok, $msg ) = $token->Delete;
                push @results, $msg;
            }
        }
        else {
            push @results, loc("Could not find token: [_1]", $args_ref->{Token});
        }
    }
    return @results;
}

=head2 ProcessSavedSearches ARGSRef => ARGSREF

Bulk enable/disable saved searches.

Returns an array of result messages.

=cut

sub ProcessSavedSearches {
    my %args = (
        ARGSRef => undef,
        @_
    );

    my @results;
    for my $id ( sort map { /SavedSearchEnabled-(\d+)-Magic/ ? $1 : () } keys %{ $args{ARGSRef} } ) {
        my $saved_search = RT::SavedSearch->new( $session{CurrentUser} );
        $saved_search->Load($id);
        if ( $saved_search->Id ) {
            my $new_disabled_value = $args{ARGSRef}{"SavedSearchEnabled-$id"} ? 0 : 1;
            next if $saved_search->Disabled == $new_disabled_value;

            if ( $saved_search->CurrentUserCanModify ) {
                my ( $ok, $msg ) = $saved_search->SetDisabled($new_disabled_value);
                push @results, loc( 'Saved search [_1]: [_2]', $saved_search->Name, $msg );
                if (!$ok) {
                    RT->Logger->warning("Couldn't update saved search $id: $msg");
                }

            }
            else {
                push @results, loc( "Saved search [_1]: Permission denied", $saved_search->Name );
            }
        }
        else {
            push @results, loc( "Saved search #[_1]: Could not find saved search", $id );
        }
    }
    return @results;
}

=head2 ProcessDashboards ARGSRef => ARGSREF

Bulk enable/disable dashboards.

Returns an array of result messages.

=cut

sub ProcessDashboards {
    my %args = (
        ARGSRef => undef,
        @_
    );

    my @results;
    for my $id ( sort map { /DashboardEnabled-(\d+)-Magic/ ? $1 : () } keys %{ $args{ARGSRef} } ) {
        my $dashboard = RT::Dashboard->new( $session{CurrentUser} );
        $dashboard->Load($id);
        if ( $dashboard->Id ) {
            my $new_disabled_value = $args{ARGSRef}{"DashboardEnabled-$id"} ? 0 : 1;
            next if $dashboard->Disabled == $new_disabled_value;

            if ( $dashboard->CurrentUserCanModify ) {
                my ( $ok, $msg ) = $dashboard->SetDisabled($new_disabled_value);
                push @results, loc( "Dashboard [_1]: [_2]", $dashboard->Name, $msg );
                if ( !$ok ) {
                    RT->Logger->warning("Couldn't update dashboard $id: $msg");
                }
            }
            else {
                push @results, loc( "Dashboard [_1]: Permission denied", $dashboard->Name );
            }
        }
        else {
            push @results, loc( "Dashboard #[_1]: Could not find saved search", $id );
        }
    }
    return @results;
}

=head3 CachedCustomFieldValues FIELD

Similar to FIELD->Values, but caches the return value of FIELD->Values
in $m->notes in anticipation of it being used again.

=cut

sub CachedCustomFieldValues {
    my $cf = shift;

    my $key = 'CF-' . $cf->Id . '-Values';

    if ($m->notes($key)) {
        # Reset the iterator so we always start from the beginning
        $m->notes($key)->GotoFirstItem;
        return $m->notes($key);
    }

    # Wasn't in the cache; grab it and cache it.
    $m->notes($key, $cf->Values);
    return $m->notes($key);
}

sub PreprocessTimeUpdates {
    RT::Interface::Web::PreprocessTimeUpdates(@_);
}


=head2 GetDashboards Objects => ARRAY, CurrentUser => CURRENT_USER

Return available dashboards that are saved in the name of objects for
specified user.

=cut

sub GetDashboards {
    my %args = (
        Objects     => undef,
        CurrentUser => $session{CurrentUser},
        DefaultAttribute => 'DefaultDashboard',
        @_,
    );

    return unless $args{CurrentUser};

    $args{Objects} ||= [ RT::Dashboard->new( $args{CurrentUser} )->ObjectsForLoading() ];

    my ($system_default) = RT::System->new( $args{'CurrentUser'} )->Attributes->Named( $args{DefaultAttribute} );
    my $default_dashboard_id = $system_default ? $system_default->Content : 0;

    my %dashboards;
    my %system_default;
    foreach my $object ( @{ $args{Objects} } ) {
        my $list = RT::Dashboards->new( $args{CurrentUser} );
        $list->Limit( FIELD => 'PrincipalID', VALUE => $object->Id );
        my $section;
        if ( ref $object eq 'RT::User' && $object->Id == $session{CurrentUser}->Id ) {
            $section = loc("My dashboards");
        }
        else {
            $section = loc( "[_1]'s dashboards", $object->Name );
        }

        while ( my $dashboard = $list->Next ) {
            # Use current logged in user to determine if to return link or not
            $dashboard->CurrentUser( $session{CurrentUser} );
            push @{ $dashboards{$section} },
                {   id        => $dashboard->Id,
                    name      => $dashboard->Name,
                    view_link => $dashboard->CurrentUserCanSee()
                    ? join( '/', RT->Config->Get('WebPath'), 'Dashboards', $dashboard->Id, $dashboard->Name )
                    : '',
                    edit_link => $dashboard->CurrentUserCanModify()
                    ? join( '/', RT->Config->Get('WebPath'), 'Dashboards', 'Queries.html?id=' . $dashboard->Id )
                    : '',
                };

            if ( $dashboard->Id == $default_dashboard_id ) {
                %system_default = ( section => $section, %{ $dashboards{$section}[-1] } );
            }
        }
    }

    if (%system_default) {
        push @{ $dashboards{ $system_default{section} } },
            {   id        => 0,
                name      => loc('System Default') . " ($system_default{name})",
                view_link => $system_default{view_link},
                edit_link => $system_default{edit_link},
            };
    }
    else {
        push @{$dashboards{"System's dashboards"}}, {
            id   => 0,
            name => loc('System Default'),
        };
    }

    for my $section ( keys %dashboards ) {
        @{ $dashboards{$section} } = sort { lc $a->{name} cmp lc $b->{name} } @{ $dashboards{$section} };
    }
    return \%dashboards;
}

=head2 BuildSearchResultPagination

Accepts a Data::Page object loaded with information about a set of
search results.

Returns an array with the pages from that set to include when displaying
pagination for those search results. This array can then be used to
generate the desired links and other UI.

=cut

sub BuildSearchResultPagination {
    my $pager = shift;
    my @pages;

    # For 10 or less, show all pages in a line, no breaks
    if ( $pager->last_page < 11 ) {
        push @pages, 1 .. $pager->last_page;
    }
    else {
        # For more pages, need to insert ellipsis for breaks
        # This creates 1 2 3...10 11 12...51 52 53
        @pages = ( 1, 2, 3 );

        if ( $pager->current_page() == 3 ) {
            # When on page 3, show 4 so you can keep going
            push @pages, ( 4 );
        }
        elsif ( $pager->current_page() == 4 ) {
            # Handle 4 and 5 without ellipsis
            push @pages, ( 4, 5 );
        }
        elsif ( $pager->current_page() == 5 ) {
            # Handle 4 and 5 without ellipsis
            push @pages, ( 4, 5, 6 );
        }
        elsif ( $pager->current_page() > 5 && $pager->current_page() < ($pager->last_page - 4) ) {
            push @pages, ( 'ellipsis',
            $pager->current_page() - 1, $pager->current_page(), $pager->current_page() + 1 );
        }

        push @pages, 'ellipsis';

        # Add padding at the end, the reverse of the above
        if ( $pager->current_page() == ($pager->last_page - 2) ) {
            push @pages, $pager->last_page - 3;
        }

        if ( $pager->current_page() == ($pager->last_page - 3) ) {
            push @pages, ( $pager->last_page - 4, $pager->last_page - 3 );
        }

        if ( $pager->current_page() == ($pager->last_page - 4) ) {
            push @pages, ( $pager->last_page - 5, $pager->last_page - 4, $pager->last_page - 3 );
        }

        # Add the end of the list
        push @pages, ( $pager->last_page - 2, $pager->last_page - 1, $pager->last_page );
    }

    return @pages;
}

=head2 GetStylesheet CurrentUser => CURRENT_USER

Return config L<RT_Config/$WebDefaultStylesheet> for specified user.

=cut

sub GetStylesheet {
    my %args = (
        CurrentUser => $session{CurrentUser},
        @_,
    );
    return $session{WebDefaultStylesheet} if $session{WebDefaultStylesheet};
    return $args{'CurrentUser'} ? $args{'CurrentUser'}->Stylesheet : RT->Config->Get('WebDefaultStylesheet');
}

sub QueryString {
    my %args = @_;
    my $u    = URI->new();
    $u->query_form(map { $_ => $args{$_} } sort keys %args);
    return $u->query;
}

sub ShortenSearchQuery {
    return @_ unless RT->Config->Get( 'EnableURLShortener', $session{CurrentUser} );
    my %query_args = @_;

    # Clean up
    delete $query_args{Page} unless ( $query_args{Page} || 1 ) > 1;
    for my $param (qw/SavedSearchId SavedChartSearchId/) {
        delete $query_args{$param} unless ( $query_args{$param} || 'new' ) ne 'new';
    }

    my $fallback;
    if ( my $sc = $HTML::Mason::Commands::DECODED_ARGS->{sc} ) {
        my $shortener = RT::Shortener->new( $session{CurrentUser} );
        $shortener->LoadByCode($sc);
        if ( $shortener->Id ) {
            $fallback = $shortener->DecodedContent;
        }
        else {
            RT->Logger->warning("Couldn't load shortener $sc");
        }
    }

    my %short_args;
    my %supported = map { $_ => 1 } @SHORTENER_SEARCH_FIELDS, @SHORTENER_CHART_FIELDS;

    # Sort to make sure BaseQuery is always processed before Query: we compare
    # them in the loop and unset BaseQuery if it's equal to Query.
    for my $field ( sort keys %supported ) {
        my $value;
        if ( exists $query_args{$field} ) {
            $value = delete $query_args{$field};
        }
        elsif ( $field eq 'RowsPerPage' && exists $query_args{Rows} ) {
            # Pages like search results support Rows too
            $value = delete $query_args{Rows};
        }
        else {
            $value = $fallback->{$field};
        }

        next unless defined $value;

        if ( $field eq 'ResultPage' && $value eq RT->Config->Get('WebPath') . '/Search/Results.html' ) {
            undef $value;
        }
        elsif ( $field eq 'BaseQuery' && $value eq ( $query_args{Query} // '' ) ) {
            undef $value;
        }
        elsif ( $field =~ /^(?:Order|OrderBy)$/ ) {
            if ( ref $value eq 'ARRAY' ) {
                $value = join '|', @$value;
            }

            # Clean up empty items
            $value = join '|', grep length, split /\|/, $value;
        }

        if ( defined $value && length $value ) {

            # Make sure data saved in db is clean
            if ( $field eq 'Format' ) {
                $value = ScrubHTML($value);
            }

            $short_args{$field} = $value;
            if ( $field eq 'ExtraQueryParams' ) {
                for my $param (
                    ref $short_args{$field} eq 'ARRAY'
                    ? @{ $short_args{$field} }
                    : $short_args{$field}
                    )
                {
                    my $value = delete $query_args{$param};
                    $short_args{$param} = $value if defined $value && length $value;
                }
            }
        }
    }
    return ( %query_args, ShortenQuery(%short_args) );
}

sub ShortenQuery {
    my $query     = QueryString(@_) or return;
    my $shortener = RT::Shortener->new( $session{CurrentUser} );
    my ( $ret, $msg ) = $shortener->LoadOrCreate( Content => $query );
    if ($ret) {
        return ( sc => $shortener->Code );
    }
    else {
        RT->Logger->error("Couldn't load or create Shortener for $query: $msg");
        return @_;
    }
}

sub _ExtractCalendarAttachmentData {

    # The VCALENDAR structure is defined recursively,
    # and this is a recursive function.

    # Notes on the VCALENDAR structure,
    # primary sources: RFCs 5545, 5546
    #   other RFCs may also apply
    #
    # Each Component may have Properties and may have Subcomponents.
    # Each of these is called an "Entry" in some documentation, and also in the Data::ICal module.
    #
    # RFC 5545 describes the structure, while RFC 5546 lists which named properties and subcomponents
    # are permitted, required, and so on.
    #
    # VCALENDAR is the top-level component, with VTIMEZONE and VEVENT as the main subcomponents
    # of interest under it.  VTIMEZINE and VEVENT may have their own subcomponents (e.g. DAYLIGHT
    # and STANDARD under VTIMEZONE).

    #VCALENDAR
    # METHOD
    #   PUBLISH (no interactivity, probably can be ignored)
    #   REQUEST (interactive, looking for responses)
    #   REPLY (a response, conveying status)
    #   ADD (add instances to a recurring series)
    #   CANCEL (cancel one or more instances)
    #   REFRESH (used by an attendee to request an update, probably can be ignored)
    #   COUNTER (used to propose alternate times, probably can be ignored)
    #   DECLINECOUNTER (probably can be ignored)
    # CALSCALE - should be absent or GREGORIAN

    #VTIMEZONE
    # use https://metacpan.org/pod/DateTime::TimeZone::ICal ?
    # TZID - how it will be referred to later
    # DAYLIGHT
    #  DTSTART - irrelevant (start of timezone applicability?)
    #  RDATE, RRULE, TZNAME, TZOFFSETFROM, TZOFFSETTO
    # STANDARD
    #  DTSTART - irrelevant (start of timezone applicability?)
    #  RDATE, RRULE, TZNAME, TZOFFSETFROM, TZOFFSETTO

    # N.B. I've never seen an invitation with multiple VTIMEZONE records, but it's not against the standard.
    #      Each non-UTC datetime MUST have a tzid, but because I've never seen more than one I'm
    #      not bothering to look at it.  This might be a problem for interpreting some attachments.

    #VEVENT
    # DTSTAMP - last-modified date/time
    # SEQUENCE - kind of like a DNS serial number
    # ORGANIZER
    #  CN - if present would be the name
    # SUMMARY
    # LOCATION
    # DESCRIPTION
    # RECURRENCE-ID - used when referring to a specific instance of a recurring event
    # DTSTART
    # DTEND / DURATION
    # EXDATE - exceptions to the recurrence rule
    # RDATE
    # RRULE

    # Since we're not interested in testing RFC5546 conformance, we're just going to use this recursive
    # function to walk the structure and cherry-pick what we want.

    # the hashref into which we put our cherry-picked data elements
    my $summary_data = shift;

    # the Data::ICal::Entry object, from somewhere in the tree
    my $entry = shift;

    # Except for the root entry, everything has a parent, and we need to know what it
    # is in order to be sure about what some of the elements mean.
    my $parent_type = shift || undef;

    my $entry_type;

    eval { $entry_type = $entry->ical_entry_type(); };

    if ($@) {
        RT::Logger->warn($@);
        RT::Logger->warn( ref $entry );
    }

    my $properties = $entry->properties();

    if ( $entry_type eq 'VCALENDAR' and exists $properties->{method} ) {
        my $method = $properties->{method}[0]->value();

        if ( $method =~ /^(REQUEST|CANCEL)$/ ) {
            $summary_data->{type} = $method;
        }
    }
    elsif ( $entry_type eq 'VTIMEZONE' and exists $properties->{tzid} ) {
        $summary_data->{timezone_name} = $properties->{tzid}[0]->value();
    }
    elsif ( $entry_type eq 'VEVENT' ) {
        for my $property_name (
            qw{organizer summary location description sequence dtstamp dtstart dtend recurrence-id attendee})
        {
            if ( exists $properties->{$property_name} ) {
                if ( $property_name eq 'attendee' ) {
                    $summary_data->{$property_name} = join ', ',
                        map { $_->value =~ /.*mailto:(.+)/i ? $1 : () } @{ $properties->{$property_name} };
                }
                else {
                    $summary_data->{$property_name} = $properties->{$property_name}[0]->value();
                }
            }
        }

        if ( exists $properties->{rrule} ) {
            $summary_data->{recurring} = 1;

            if ( exists $properties->{exdate} ) {
                $summary_data->{exceptions} = 1;
            }
        }
    }

    foreach my $subentry ( @{ $entry->entries } ) {
        _ExtractCalendarAttachmentData( $summary_data, $subentry, $entry_type );
    }
}


=head2 ParseCalendarData( RawData => $cal_data )

Takes the raw data of an ICal file and parses it for useful data.

Returns a hashref of the interesting bits, or undef if it couldn't parse the data.

=cut

sub ParseCalendarData {
    require Data::ICal;

    my %args = (
        RawData => undef,
        @_,
    );

    return unless $args{RawData};

    my $cal_item = Data::ICal->new( data => $args{RawData} );

    if ( ref $cal_item and $cal_item->isa('Data::ICal::Entry') ) {
        my %calendar_info = (
            location => loc('unspecified'),
            sequence => 0,
            type     => 'Unknown calendar attachment',    # loc
        );

        _ExtractCalendarAttachmentData( \%calendar_info, $cal_item );

        if ( exists $calendar_info{timezone_name} ) {
            $calendar_info{timezone_text} = $calendar_info{timezone_name};
        }

        foreach my $datetime (qw(dtstamp dtstart dtend)) {

            # dates with a trailing 'Z' actually are in UTC while the other dates are in some
            # other timezine and the best we can do is to use their values unmodified, which
            # is most easily accomplished by using UTC.

            next unless exists $calendar_info{$datetime};

            # it could be date without time
            if ( $calendar_info{$datetime} =~ /^\d{8}$/ ) {
                my $date = RT::Date->new( $session{'CurrentUser'} );
                $date->Set( Format => 'iso', Value => "$calendar_info{$datetime}00:00:00" );
                $calendar_info{$datetime} = $date->AsString( Time => 0, Timezone => 'UTC' );
            }
            else {
                my $date = RT::Date->new( $session{'CurrentUser'} );
                $date->Set( Format => 'iso', Value => $calendar_info{$datetime} );

                if ( $calendar_info{$datetime} =~ /Z$/ ) {

                    # explicitly in UTC, so we know when it is, so go ahead and present it in the user's timezone
                    $calendar_info{$datetime} = $date->AsString();
                }
                else {
                    $calendar_info{$datetime} = $date->AsString( Timezone => 'UTC' ) . ' '
                        . ( $calendar_info{timezone_text} || loc("unknown timezone") );
                }
            }
        }

        if ( $calendar_info{organizer} ) {
            $calendar_info{organizer} =~ s/^MAILTO://i;
        }

        return \%calendar_info;
    }

    return undef;
}

sub PreprocessTransactionSearchQuery {
    my %args = (
        Query      => undef,
        ObjectType => 'RT::Ticket',
        @_
    );

    my @limits;
    if ( $args{ObjectType} eq 'RT::Ticket' ) {
        if ( $args{Query} !~ /^TicketType = 'ticket' AND ObjectType = '$args{ObjectType}' AND (.+)/ ) {
            require RT::Interface::Web::QueryBuilder::Tree;
            my $tree = RT::Interface::Web::QueryBuilder::Tree->new;
            my @results = $tree->ParseSQL(
                Query       => $args{Query},
                CurrentUser => $session{CurrentUser},
                Class       => 'RT::Transactions',
            );

            # Errors will be handled in FromSQL later, so it's safe to simply return here
            return $args{Query} if @results;

            if ( lc( $tree->getNodeValue // '' ) eq 'or' ) {
                $args{Query} = "( $args{Query} )";
            }

            @limits = (
                q{TicketType = 'ticket'},
                qq{ObjectType = '$args{ObjectType}'},
                $args{Query},
            );
        }
        else {
            @limits = $args{Query};
        }
    }
    else {
        # Other ObjectTypes are not supported for now
        @limits = 'id = 0';
    }
    return join ' AND ', @limits;
}

# If you want to apply CSS, like colors, to SVG icons, they must be inlined
# with a svg tag. Currently this is the only way to allow regular CSS
# cascading to work, so this is a better option than using <img> tags
# and not being able to match colors for different themes, for
# example. This has some drawbacks, like making each page a bit
# heavier and not being able to cache the icons. We accept this to
# be able to use SVGs.

# Inline content also avoids seeing images jump onto the page last
# when added via CSS+JS as provided with some icon libraries.

# This is a single place to store and manage the SVG images and icons
# rather than pasting svg markup in many different places in templates.

sub GetSVGImage {
    my %args = (
        Name         => '',
        Title      => '',
        ExtraClasses => '',
        Size         => 16,
        @_
    );

    my $class = 'bi bi-' . $args{'Name'};
    $class .= ' ' . $args{'ExtraClasses'} if $args{'ExtraClasses'};

    my $svg = qq{<svg xmlns="http://www.w3.org/2000/svg" width="$args{Size}" height="$args{Size}" fill="currentColor" class="$class" viewBox="0 0 16 16" role="img"};

    if ( $args{'Title'} ) {
        $svg .= q{ data-bs-toggle="tooltip" title="} . $m->interp->apply_escapes( $args{Title}, 'h' ) . q{"};
        $svg .= q{ aria-label="} . $m->interp->apply_escapes( $args{Title}, 'h' ) . q{"};
    }
    $svg .= '>';
    my $config = RT->Config->Get('SVG') || {};
    if ( length $config->{$args{'Name'}} ) {
        $svg .= $config->{$args{'Name'}} . '</svg>';
    }
    else {
        $svg = qq{<span class="error">SVG $args{'Name'} not found</span>};
    }

    return $svg;
}

=head2 GetPageLayout Object => $Object, Page => $Page

L<RT_Config/%PageLayoutMapping> contains display configuration for various objects
and pages. This method extracts and returns corresponding part for the given
C<$Object> and C<$Page>.

=cut

sub GetPageLayout {
    my %args = (
        Object => '',
        Page   => 'Display',
        @_,
    );

    return unless $args{Object};
    my $class;
    if ( $args{Object}->isa('RT::Queue') ) {
        $class = 'RT::Ticket';
    }
    elsif ( $args{Object}->isa('RT::Catalog') ) {
        $class = 'RT::Asset';
    }
    else {
        $class = ref $args{Object};
    }

    my $displays = RT->Config->Get('PageLayoutMapping')->{$class}{ $args{Page} };
    my $layout_name;
    for my $display (@$displays) {
        my $type = $display->{'Type'};
        if ( $type eq 'Queue' ) {
            my $layout = $display->{Layout} or next;
            my $name
                = $args{Object}->isa('RT::Queue')
                ? $args{Object}->__Value('Name')
                : $args{Object}->QueueObj->__Value('Name');
            if ( $layout->{$name} ) {
                $layout_name = $layout->{$name};
                last;
            }
        }
        elsif ( $type eq 'Catalog' ) {
            my $layout = $display->{Layout} or next;
            my $name
                = $args{Object}->isa('RT::Catalog')
                ? $args{Object}->__Value('Name')
                : $args{Object}->CatalogObj->__Value('Name');
            if ( $layout->{$name} ) {
                $layout_name = $layout->{$name};
                last;
            }
        }
        elsif ( $type =~ /^CustomField\.\{(.+)\}$/ ) {
            my $layout = $display->{Layout} or next;

            # Determine if the CF is applied to this object
            my $cf = $args{Object}->LoadCustomFieldByIdentifier($1);
            next unless $cf && $cf->Id;

            if ( my $value = $args{Object}->FirstCustomFieldValue($1) ) {
                if ( $layout->{$value} ) {
                    $layout_name = $layout->{$value};
                    last;
                }
            }
        }
        elsif ( $type eq 'Default' ) {
            $layout_name = $display->{Layout};
        }
        else {
            RT->Logger->warning("Display type $type is not supported");
        }
    }

    my $display_layout = RT->Config->Get('PageLayouts')->{$class}{ $args{Page} };
    if ( $display_layout->{$layout_name} ) {
        return $display_layout->{$layout_name};
    }
    else {
        RT->Logger->warning("Invalid layout $layout_name");
    }
    return;
}

=head2 ValidatePageLayoutName NAME

Returns 1 if NAME is acceptable as a page layout name, otherwise
C<(0, MESSAGE)>.

Page layout names are the keys of L<RT_Config/%PageLayouts> and are passed
in URLs, so they are limited to ASCII alphanumerics, underscores, dashes,
and spaces.

=cut

sub ValidatePageLayoutName {
    my $name = shift;

    return ( 0, loc('Invalid Name') ) unless defined $name && length $name;

    return ( 0, loc('Page Layout Name may only contain alphanumeric characters, underscores, dashes, and spaces') )
        if $name =~ /[^A-Za-z0-9_ -]/;

    return 1;
}

=head2 PageLayoutHasWidget Object => $Object, Page => $Page, Widget => $Widget

Returns true if the page layout for the given C<$Object> and C<$Page>, as
returned by L</GetPageLayout>, contains the widget named C<$Widget>.

=cut

sub PageLayoutHasWidget {
    my %args = (
        Object => '',
        Page   => 'Display',
        Widget => '',
        @_,
    );

    my $config = GetPageLayout( Object => $args{Object}, Page => $args{Page} ) or return 0;
    $config = $config->{Content} if ref $config eq 'HASH';
    return _LayoutItemHasWidget( $config, $args{Widget} ) ? 1 : 0;
}

sub _LayoutItemHasWidget {
    my ( $item, $widget ) = @_;

    if ( ref $item eq 'ARRAY' ) {
        return scalar grep { _LayoutItemHasWidget( $_, $widget ) } @$item;
    }
    elsif ( ref $item eq 'HASH' ) {
        return _LayoutItemHasWidget( $item->{Elements} || $item->{Name}, $widget );
    }
    elsif ( defined $item ) {
        my ($name) = split /:/, $item, 2;
        return $name eq $widget;
    }
    return 0;
}

=head2 GetAvailableWidgets Class => $Class, Page => $Page

Returns a list of available widgets for the given C<$Class> and C<$Page>.

=cut

sub GetAvailableWidgets {
    my %args = (
        Class => 'RT::Ticket',
        Page  => 'Display',
        @_,
    );

    if ( $args{Class} eq 'RT::Dashboard' ) {

        my @widgets = map {
                section      => 'Component',
                # show a friendly label like '/RTIR/Elements/WorkWithConstituency' => 'RTIR WorkWithConstituency'
                label        => join( ' ', grep { $_ ne 'Elements' } split '/', $_ ),
                portlet_type => 'component',
                component    => $_,
                description  => $_,
                path         => m{^/} ? $_ : "/Elements/$_",
            },
            ( $args{Page} // '' ) eq 'SelfService'
                ? @{ RT->Config->Get('SelfServicePageComponents') || [] }
                : @{ RT->Config->Get('HomepageComponents') || [] };

        my @objs =
            RT::SavedSearch->new( $session{CurrentUser} )->ObjectsForLoading
            if $session{'CurrentUser'}->HasRight(
                Right  => 'LoadSavedSearch',
                Object => RT->System,
            );

        for my $object (@objs) {
            my @items;
            my $object_id = ref($object) . '-' . $object->Id;
            my $section
                = $object->isa('RT::System') ? loc('System')
                : $object->isa('RT::Group')  ? $object->Label
                :                              $object->Name;


            # saved searches and charts
            my $saved_searches = $object->SavedSearches;
            while ( my $saved_search = $saved_searches->Next ) {
                my $item = {
                    section      => $section,
                    label        => join( ': ', loc( $saved_search->Type ), $saved_search->Name ),
                    portlet_type => 'search',
                    id           => $saved_search->Id,
                    description  => join( ': ', $saved_search->Type, $saved_search->Name ),
                };

                $item->{tooltip} = loc('Warning: may not be visible to all viewers')
                    unless $saved_search->IsVisibleTo( $args{Dashboard}->PrincipalId );
                push @items, $item;
            }

            my $dashboards = $object->Dashboards;
            while ( my $dashboard = $dashboards->Next ) {
                next if $dashboard->Id == $args{Dashboard}->id;
                my $item = {
                    section      => $section,
                    label        => join( ': ', loc('Dashboard'), $dashboard->Name ),
                    portlet_type => 'dashboard',
                    id           => $dashboard->Id,
                    description  => $dashboard->Name,
                };

                $item->{tooltip} = loc('Warning: may not be visible to all viewers')
                    unless $dashboard->IsVisibleTo( $args{Dashboard}->PrincipalId );

                push @items, $item;
            }

            push @widgets, sort { lc( $a->{label} ) cmp lc( $b->{label} ) } @items;
        }

        my $links_articles = RT::Articles->new( $session{CurrentUser} );
        $links_articles->LimitToEnabled;
        $links_articles->Limit(
            FIELD => 'Type',
            VALUE => 'Links',
        );
        my $section = loc('Articles');
        my @article_widgets;
        while ( my $article = $links_articles->Next ) {
            my $widget = {
                section      => $section,
                label        => loc('Links') . ': ' . $article->Name,
                portlet_type => 'articlelinks',
                id           => $article->Id,
                description  => loc('Links') . ': ' . $article->Name,
            };
            push @article_widgets, $widget;
        }
        push @widgets, sort { lc( $a->{label} ) cmp lc( $b->{label} ) } @article_widgets;

        return @widgets;
    }

    my $widget_path;
    if ( $args{Page} =~ s/^SelfService // ) {
        $widget_path = '/SelfService';
    }
    $widget_path .= "/$1/Widgets/$args{Page}/" if $args{Class} =~ /RT::(.+)/;
    my %widget;
    for my $root ( $m->interp->comp_root_array ) {
        for my $path ( $m->interp->resolver->glob_path( "$widget_path*", $root->[1] ) ) {
            $widget{$1} = 1 if $path =~ m{.+/(.+)};
        }
    }
    return sort keys %widget;
}

=head2 ValidateWidgets Class => $Class, Content => ARRAYREF, AvailableWidgets => ARRAYREF

Checks that every widget in page layout or dashboard content is in the
list L</GetAvailableWidgets> returned for the same class and page. Pass
C<RT::Dashboard> as C<$Class> for dashboard content.

Returns a tuple of (status, messages).

=cut

sub ValidateWidgets {
    my %args = (
        Class            => 'RT::Ticket',
        Content          => undef,
        AvailableWidgets => undef,
        @_,
    );

    return ( 0, loc('Invalid Content') ) unless ref $args{Content} eq 'ARRAY';

    my $is_dashboard = $args{Class} eq 'RT::Dashboard';
    my $key_for      = sub {
        my $item = shift;
        if ($is_dashboard) {
            return join '-', $item->{portlet_type} // '', $item->{component} || $item->{id} // ''
                if ref $item eq 'HASH';
        }
        else {
            my $name = ref $item eq 'HASH' ? $item->{Name} : $item;
            return ( split /:/, $name, 2 )[0] // '' if defined $name && !ref $name;
        }
        return ref $item ? JSON::to_json( $item, { canonical => 1 } ) : $item // '';
    };

    my %available = map { $key_for->($_) => 1 } @{ $args{AvailableWidgets} || [] };

    my @invalid;
    my $check = sub {
        my $key = $key_for->(shift);
        push @invalid, $key unless $available{$key};
    };

    for my $row ( @{ $args{Content} } ) {
        if ( !$is_dashboard && !( ref $row eq 'HASH' && exists $row->{Elements} ) ) {
            $check->($row);
            next;
        }

        unless ( ref $row eq 'HASH' && ref $row->{Elements} eq 'ARRAY' ) {
            push @invalid, $key_for->($row);
            next;
        }

        for my $element ( @{ $row->{Elements} } ) {
            $check->($_) for ref $element eq 'ARRAY' ? @$element : $element;
        }
    }

    return ( 0, map { loc( 'Invalid widget: [_1]', $_ ) } @invalid ) if @invalid;
    return 1;
}

=head2 UpdateConfig Name => $Name, Value => $Value

Update Config C<$Name>. It will create L<RT::Configuration> if needed.

Returns a tuple of (status, message).

=cut

sub UpdateConfig {
    my %args = (
        Name        => '',
        Value       => '',
        CurrentUser => $session{CurrentUser},
        @_,
    );
    return ( 0, $args{CurrentUser}->loc('Missing Name') ) unless $args{Name};

    my $conf = RT::Configuration->new( $args{CurrentUser} );
    $conf->LoadByCols( Name => $args{Name}, Disabled => 0 );
    my ( $ret, $msg );
    if ( $conf->Id ) {
        ( $ret, $msg ) = $conf->SetContent( $args{Value} );
    }
    else {
        ( $ret, $msg ) = $conf->Create(
            Name    => $args{Name},
            Content => $args{Value},
        );
    }
    return ( $ret, $msg );
}

=head2 GetDefaultDashboard

Returns an array of current user's default dashboard object(undef if not
found) and possible messages.

=cut

sub GetDefaultDashboard {
    my $user = $session{'CurrentUser'}->UserObj;

    my ($system_default)  = RT::System->new( $session{'CurrentUser'} )->Attributes->Named('DefaultDashboard');
    my $system_default_id = $system_default ? $system_default->Content : 0;
    my $dashboard_id      = $user->Preferences( DefaultDashboard => $system_default_id ) or return;

    # Allow any user to read system default dashboard
    my $dashboard
        = RT::Dashboard->new( $system_default_id == $dashboard_id ? RT->SystemUser : $session{'CurrentUser'} );
    my ( $ok, $msg ) = $dashboard->LoadById($dashboard_id);
    if ( !$ok ) {
        my $user_msg = loc('Unable to load selected dashboard, it may have been deleted');
        if ( $dashboard_id == $system_default_id ) {
            RT->Logger->warn("Unable to load dashboard: $msg");
            return( undef, $user_msg );
        }
        else {
            my ( $ok, $sys_msg ) = $dashboard->LoadById($system_default_id);
            if ($ok) {
                my ( $ok, $msg ) = $user->DeletePreferences('DefaultDashboard');
                RT->Logger->error( "Couldn't delete DefaultDashboard of user " . $user->Name . ": $msg" ) unless $ok;
                return( $dashboard, $user_msg, loc('Setting homepage to system default homepage') );
            }
            else {
                RT->Logger->warn("Unable to load dashboard: $msg $sys_msg");
                return( undef, $user_msg );
            }
        }
    }
    return $dashboard;
}

=head2 GetInvalidFields Object => $Object

Returns a list of fields that are marked as invalid by server.

=cut

sub GetInvalidFields {
    my %args = @_;
    my @fields;
    foreach my $note ( keys %{$m->notes} ) {
        if ( $note =~ /^InvalidField\-(\d+)(?:-(.+))?/ ) {
            my $cf_id    = $1;
            my $grouping = $2;
            my $cf = RT::CustomField->new($session{'CurrentUser'});
            my ($ok, $msg) = $cf->Load($cf_id);
            if ( $cf->Id ) {
                push @fields,
                    GetCustomFieldInputName(
                        CustomField => $cf,
                        Grouping    => $grouping,
                        # Do not pass misleading ticket object in case it's a txn cf.
                        $cf->ObjectTypeFromLookupType eq ref $args{Object} ? ( Object => $args{Object} ) : (),
                    );
            }
            else {
                RT->Logger->error("Unable to load custom field $cf_id: $msg") unless $ok;
            }
        }
    }
    return @fields;
}

=head2 LoadComponent $PATH

Takes a mason component path and returns the corresponding L<HTML::Mason::Component> object.

Aborts if it can't be loaded.

=cut

sub LoadComponent {
    my $path = shift;
    my $comp;
    eval { $comp = $m->fetch_comp($path) };
    if ($@) {
        RT->Logger->warning("Error loading $path: $@");
        Abort( loc('Error'), SuppressHeader => 1 );
    }
    return $comp;
}

=head2 ProcessEmailAddresses( Field => $FIELD, Value => $VALUE, Label => $LABEL, ARGSRef => $ARGSREF )

Process email addresses in C<$VALUE> and filter out invalid items, including
RT internal addresses.

Returns a tuple of 2 items:

The first is an arrayref that contains filtered addresses, the second is an
arrayref that contains error messsages if any.

=cut

sub ProcessEmailAddresses {
    my %args = (
        Field   => undef,
        Value   => undef,
        Label   => undef,
        ARGSRef => undef,
        @_,
    );
    my $ARGSRef = $args{ARGSRef} || {};
    $args{Label} //= loc( $args{Field} );

    my @list = RT::EmailParser->_ParseEmailAddress( $args{Value} );

    my ( @emails, @errors );
    my $recipient_check = RT::Ticket->new( $session{CurrentUser} );
    foreach my $entry (@list) {
        if ( $entry->{type} eq 'mailbox' ) {
            my $email = $entry->{value};
            if ( RT::EmailParser->IsRTAddress( $email->address ) ) {
                push @errors,
                    loc( "[_1] is an address RT receives mail at. Adding it as a '[_2]' would create a mail loop",
                        $email->format, $args{Label}, );
            }
            else {
                if (   $email->format eq $email->address
                    && $ARGSRef->{ join '-', $args{Field}, $email->address }
                    && $ARGSRef->{ join '-', $args{Field}, $email->address } ne $email->address )
                {
                    push @emails, $ARGSRef->{ join '-', $args{Field}, $email->address };
                }
                else {
                    push @emails, $email->format;
                }
            }
        }
        else {
            my ( $principals, $messages ) = $recipient_check->ParseInputPrincipals( $entry->{value} );
            if ( !$principals->[0] ) {
                push @errors,
                    loc( "Couldn't add '[_1]' to '[_2]': [_3]", $entry->{value}, $args{Label}, $messages->[0] );
            }
            else {
                push @emails, $entry->{value};
            }
        }
    }
    return ( \@emails, \@errors );
}

=head2 GetCustomFieldSearchOperator CustomField => $CUSTOM_FIELD

For the given custom field object, returns a hash reference that contains
search operator info like the corresponding mason component and its
arguments.

=cut

sub GetCustomFieldSearchOperator {
    my %args = (
        CustomField => undef,
        @_,
    );

    if ( $args{CustomField}->Type =~ /^Date(Time)?$/ ) {
        return {
            Type      => 'component',
            Path      => '/Elements/SelectDateRelation',
            Arguments => {},
        };
    }
    elsif ( $args{CustomField}->Type =~ /^IPAddress(Range)?$/ ) {
        return {
            Type      => 'component',
            Path      => '/Elements/SelectIPRelation',
            Arguments => {
                Default => '=',
            },
        };
    }
    elsif ( $args{CustomField}->Type eq 'Select' ) {
        return {
            Type      => 'component',
            Path      => '/Elements/SelectCustomFieldOperator',
            Arguments => {
                Options => [ loc('is'), loc("isn't") ],
                Values  => [ '=',       '!=' ],
                Default => '=',
            },
        };
    }
    else {
        return {
            Type      => 'component',
            Path      => '/Elements/SelectCustomFieldOperator',
            Arguments => {
                Default => 'LIKE',
            },
        };
    }
}


=head2 ProcessQueryForFilters( Class => 'RT::Tickets', Query => $ARGS{Query}, BaseQuery => $ARGS{BaseQuery} )

Parse a query to pull out any query terms to help with filtering, like queue
names, status, etc.

Returns a hashref with the parsed query information.

=cut

sub ProcessQueryForFilters {
    my %args = (
        Class         => undef,
        Query         => undef,
        BaseQuery     => undef,
        @_,
    );

    return unless $args{'Class'} && $args{'Query'} && $args{'BaseQuery'};

    my %filter_data;

    if ( $args{Class} eq 'RT::Tickets' ) {
        my $tickets = RT::Tickets->new( $session{CurrentUser} );
        my ($ok) = $tickets->FromSQL( $args{Query} );
        return unless $ok && ( $args{BaseQuery} || $tickets->Count );

        my @queues;

        my $tree = RT::Interface::Web::QueryBuilder::Tree->new;
        $tree->ParseSQL( Query => $args{BaseQuery} || $args{Query}, CurrentUser => $session{'CurrentUser'} );
        my $referenced_queues = $tree->GetReferencedQueues;
        for my $name_or_id ( keys %$referenced_queues ) {
            my $queue = RT::Queue->new( $session{CurrentUser} );
            $queue->Load($name_or_id);
            if ( $queue->id ) {
                push @queues, $queue;
            }
        }

        my %status;
        my @lifecycles;

        if (@queues) {
            my %lifecycle;
            for my $queue (@queues) {
                next if $lifecycle{ $queue->Lifecycle }++;
                push @lifecycles, $queue->LifecycleObj;
            }
        }
        else {
            @lifecycles = map { RT::Lifecycle->Load( Type => 'ticket', Name => $_ ) } RT::Lifecycle->List('ticket');
        }

        for my $lifecycle (@lifecycles) {
            $status{$_} = 1 for $lifecycle->Valid;
        }
        delete $status{deleted};

        if ( !@queues ) {
            my $queues = RT::Queues->new( $session{CurrentUser} );
            $queues->UnLimit;

            while ( my $queue = $queues->Next ) {
                push @queues, $queue;
                last if @queues == 100;    # TODO make a config for it
            }
        }

        my %filter;

        if ( $args{BaseQuery} && $args{BaseQuery} ne $args{Query} ) {
            my $query = $args{Query};
            $query =~ s!^\s*\(?\s*\Q$args{BaseQuery}\E\s*\)? AND !!;
            my $tree = RT::Interface::Web::QueryBuilder::Tree->new;
            $tree->ParseSQL( Query => $query, CurrentUser => $session{'CurrentUser'} );
            $tree->traverse(
                sub {
                    my $node = shift;

                    return if $node->isRoot;
                    return unless $node->isLeaf;

                    my $clause = $node->getNodeValue();
                    if ( $clause->{Key} =~ /^Queue/ ) {
                        my $queue = RT::Queue->new( $session{CurrentUser} );
                        $queue->Load( $clause->{Value} );
                        if ( $queue->id ) {
                            $filter{ $clause->{Key} }{ $queue->id } = 1;
                        }
                    }
                    elsif ( $clause->{Key} =~ /^(?:Status|SLA|Type)/ ) {
                        $filter{ $clause->{Key} }{ $clause->{Value} } = 1;
                    }
                    elsif ( $clause->{Key}
                        =~ /^(?:(?:Initial|Final)?Priority|Time(?:Worked|Estimated|Left)|id|Told|Starts|Started|Due|Resolved|Created|LastUpdated\b)/
                        )
                    {
                        $filter{ $clause->{Key} }{ $clause->{Op} } = $clause->{Value};
                    }
                    else {
                        my $value = $clause->{Value};
                        $value =~ s!\\([\\"])!$1!g;
                        my $key = $clause->{Key};
                        my $cf;
                        if ( $key eq 'CustomField' ) {
                            $key .= ".$clause->{Subkey}";
                            my ($cf_name) = $clause->{Subkey} =~ /{(.+)}/;
                            $cf = RT::CustomField->new( RT->SystemUser );
                            $cf->Load($cf_name);
                        }
                        elsif ( $key eq 'CustomRole' ) {
                            $key .= ".$1" if $clause->{Subkey} =~ /(\{.+?\})/;
                        }
                        if ( $cf && $cf->id && $cf->Type eq 'Select' ) {
                            $filter{$key}{$value} = 1;
                        }
                        else {
                            $filter{$key} = $value;
                        }
                    }
                }
            );
            $filter{Requestors} = $filter{Requestor} if $filter{Requestor};
        }
        %filter_data = ( status => \%status, queues => \@queues, filter => \%filter );
    }
    elsif ( $args{Class} eq 'RT::Assets' ) {
        my $assets = RT::Assets->new( $session{CurrentUser} );
        my ($ok) = $assets->FromSQL( $args{Query} );
        return unless $ok && ( $args{BaseQuery} || $assets->Count );

        my @catalogs;

        my $tree = RT::Interface::Web::QueryBuilder::Tree->new;
        $tree->ParseSQL(
            Query       => $args{BaseQuery} || $args{Query},
            CurrentUser => $session{'CurrentUser'},
            Class       => 'RT::Assets',
        );
        my $referenced_catalogs = $tree->GetReferencedCatalogs;
        for my $name_or_id ( keys %$referenced_catalogs ) {
            my $catalog = RT::Catalog->new( $session{CurrentUser} );
            $catalog->Load($name_or_id);
            if ( $catalog->id ) {
                push @catalogs, $catalog;
            }
        }

        my %status;
        my @lifecycles;

        if (@catalogs) {
            my %lifecycle;
            for my $catalog (@catalogs) {
                next if $lifecycle{ $catalog->Lifecycle }++;
                push @lifecycles, $catalog->LifecycleObj;
            }
        }
        else {
            @lifecycles = map { RT::Lifecycle->Load( Type => 'asset', Name => $_ ) } RT::Lifecycle->List('asset');
        }

        for my $lifecycle (@lifecycles) {
            $status{$_} = 1 for $lifecycle->Valid;
        }
        delete $status{deleted};

        if ( !@catalogs ) {
            my $catalogs = RT::Catalogs->new( $session{CurrentUser} );
            $catalogs->UnLimit;

            while ( my $catalog = $catalogs->Next ) {
                push @catalogs, $catalog;
                last if @catalogs == 100;    # TODO make a config for it
            }
        }

        my %filter;

        if ( $args{BaseQuery} && $args{BaseQuery} ne $args{Query} ) {
            my $query = $args{Query};
            $query =~ s!^\s*\(?\s*\Q$args{BaseQuery}\E\s*\)? AND !!;
            my $tree = RT::Interface::Web::QueryBuilder::Tree->new;
            $tree->ParseSQL( Query => $query, CurrentUser => $session{'CurrentUser'}, Class => 'RT::Assets' );
            $tree->traverse(
                sub {
                    my $node = shift;

                    return if $node->isRoot;
                    return unless $node->isLeaf;

                    my $clause = $node->getNodeValue();
                    if ( $clause->{Key} =~ /^Catalog/ ) {
                        my $catalog = RT::Catalog->new( $session{CurrentUser} );
                        $catalog->Load( $clause->{Value} );
                        if ( $catalog->id ) {
                            $filter{ $clause->{Key} }{ $catalog->id } = 1;
                        }
                    }
                    elsif ( $clause->{Key} eq 'Status' ) {
                        $filter{ $clause->{Key} }{ $clause->{Value} } = 1;
                    }
                    elsif ( $clause->{Key} =~ /^(?:id|Created|LastUpdated\b)/ ) {
                        $filter{ $clause->{Key} }{ $clause->{Op} } = $clause->{Value};
                    }
                    else {
                        my $value = $clause->{Value};
                        $value =~ s!\\([\\"])!$1!g;
                        my $key = $clause->{Key};
                        my $cf;
                        if ( $key eq 'CustomField' ) {
                            $key .= ".$clause->{Subkey}";
                            my ($cf_name) = $clause->{Subkey} =~ /{(.+)}/;
                            $cf = RT::CustomField->new( RT->SystemUser );
                            $cf->Load($cf_name);
                        }
                        elsif ( $key eq 'CustomRole' ) {
                            $key .= ".$1" if $clause->{Subkey} =~ /(\{.+?\})/;
                        }
                        if ( $cf && $cf->id && $cf->Type eq 'Select' ) {
                            $filter{$key}{$value} = 1;
                        }
                        else {
                            $filter{$key} = $value;
                        }
                    }
                }
            );
            $filter{Contacts} = $filter{Contact} if $filter{Contact};
        }
        %filter_data = ( status => \%status, catalogs => \@catalogs, filter => \%filter );
    }

    return \%filter_data;
}

=head2 GetPortletSearchSettings

Returns a hashref of settings that should override the saved search defaults
when displaying a search in a dashboard or other portlet context.

Takes optional named parameters:

=over 4

=item SavedSearch

An RT::SavedSearch object. If provided, will check for user preferences
associated with this saved search.

=item sc

A shortener code string. If provided, will expand the shortener and use
any settings it contains.

=back

The function checks for user preferences stored via the Prefs/Search.html page.
These preferences can include: Format, Order, OrderBy, and RowsPerPage.

For RowsPerPage specifically, if no value is found from the saved search,
user preferences or the shortener, it falls back to
RT->Config->Get('DefaultSearchResultRowsPerPage'),
then to 50 as a hardcoded default.

Returns a hashref that may contain any of: Format, Order, OrderBy, Rows.
Only keys with defined values are included.

Additionally, if user preferences were found for this search, the returned
hashref will include C<HasUserPreferences> set to 1.

=cut

sub GetPortletSearchSettings {
    my %args = (
        SavedSearch => undef,
        sc          => undef,
        @_,
    );

    my %settings;

    # Check SavedSearch for settings
    if ( my $search = $args{SavedSearch} ) {
        if ( $search && $search->Id ) {
            # First, load settings from the saved search content
            if ( $search->can('Content') ) {
                my $content = $search->Content || {};
                $settings{Rows} = $content->{RowsPerPage} if defined $content->{RowsPerPage};
            }

            # Then, overlay user preferences if they exist
            my $user = $HTML::Mason::Commands::session{CurrentUser}->UserObj;
            my $prefs = $user->Preferences( 'RT::SavedSearch-' . $search->Id );

            if ( $prefs && ref $prefs eq 'HASH' && keys %$prefs ) {
                # Note: RowsPerPage in prefs becomes Rows in override
                $settings{Format}  = $prefs->{Format}  if defined $prefs->{Format};
                $settings{Order}   = $prefs->{Order}   if defined $prefs->{Order};
                $settings{OrderBy} = $prefs->{OrderBy} if defined $prefs->{OrderBy};
                $settings{Rows}    = $prefs->{RowsPerPage} if defined $prefs->{RowsPerPage};

                # Flag that user preferences exist for this search
                $settings{HasUserPreferences} = 1;
            }
        }
    }

    # If sc (shortener code) is provided, expand it and use its settings.
    # When both SavedSearch and sc are present (e.g., pagination/sort links),
    # sc contains the current runtime state including any overrides (Rows from
    # MyRT, sort changes, etc.) and should take precedence.
    if ( my $sc = $args{sc} ) {
        my %sc_args = ( sc => $sc );
        RT::Interface::Web::ExpandShortenerCode( \%sc_args );

        $settings{Format}  = $sc_args{Format}      if defined $sc_args{Format};
        $settings{Order}   = $sc_args{Order}       if defined $sc_args{Order};
        $settings{OrderBy} = $sc_args{OrderBy}     if defined $sc_args{OrderBy};
        $settings{Rows}    = $sc_args{RowsPerPage} if defined $sc_args{RowsPerPage};
    }

    # For Rows, fall back to config default, then hardcoded default
    $settings{Rows} //= RT->Config->Get('DefaultSearchResultRowsPerPage') // 50;

    return \%settings;
}

sub GenerateUniqueId {
    return 'rt-' . lc Data::GUID->new->as_string();
}

package RT::Interface::Web;
require RT::Base;
RT::Base->_ImportOverlays();

1;
