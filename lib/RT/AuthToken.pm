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

use strict;
use warnings;
use 5.26.3;

package RT::AuthToken;
use base 'RT::Record';

require RT::User;
require RT::Util;
require RT::AuthTokens;

use Digest::SHA ();
use Encode ();

# UpdateLastUsed writes LastUsed at most this often, in seconds, so that a
# client sending many requests doesn't cause a database write for each one.
our $LAST_USED_GRANULARITY = 60;

=head1 NAME

RT::AuthToken - Represents an authentication token for a user

=cut

=head1 METHODS

=head2 Create PARAMHASH

Create takes a hash of values and creates a row in the database.  Available
keys are:

=over 4

=item Owner

The user ID for whom this token will authenticate. If it's not the AuthToken
object's CurrentUser, then the AdminUsers permission is required.

=item Description

A human-readable description of what this token will be used for.

=item Expires

An optional date for when this token should expire.

=back

Returns a tuple of (status, msg) on failure and (id, msg, authstring) on
success. Note that this is the only time the authstring will be directly
readable (it is stored in the database only as a SHA-256 digest), so use
this opportunity to capture it.

=cut

sub Create {
    my $self = shift;
    my %args = (
        Owner       => undef,
        Description => '',
        @_,
    );

    return (0, $self->loc("Permission Denied"))
        unless $self->CurrentUserHasRight('ManageAuthTokens');

    return (0, $self->loc("Owner required"))
        unless $args{Owner};

    return (0, $self->loc("Permission Denied"))
        unless $args{Owner} == $self->CurrentUser->Id
            || $self->CurrentUserHasRight('AdminUsers');

    my $token = $self->_GenerateToken;
    unless ( defined $token ) {
        RT->Logger->error("Couldn't generate an auth token for user $args{Owner}");
        return (0, $self->loc("Could not generate a secure token"));
    }

    my $crypted = $self->_CryptToken($token);

    # delete Expires arg if it is empty
    delete $args{Expires} unless $args{Expires};

    my ( $id, $msg ) = $self->SUPER::Create(
        Token => $crypted,
        map { $_ => $args{$_} } grep {exists $args{$_}}
            qw(Owner Description Expires),
    );
    unless ($id) {
        return (0, $self->loc("Authentication token create failed: [_1]", $msg));
    }

    my $authstring = $self->_BuildAuthString($self->Owner, $token, $id);

    return ($id, $self->loc('Authentication token created'), $authstring);
}

=head2 CurrentUserCanSee

Returns true if the current user can see the AuthToken

=cut

sub CurrentUserCanSee {
    my $self = shift;

    return 0 unless $self->CurrentUserHasRight('ManageAuthTokens');

    return 0 unless $self->__Value('Owner') == $self->CurrentUser->Id
                 ||  $self->CurrentUserHasRight('AdminUsers');

    return 1;
}

=head2 SetOwner

Not permitted

=cut

sub SetOwner {
    my $self = shift;
    return (0, $self->loc("Permission Denied"));
}

=head2 SetToken

Not permitted

=cut

sub SetToken {
    my $self = shift;
    return (0, $self->loc("Permission Denied"));
}

=head2 Delete

Checks ACL

=cut

sub Delete {
    my $self = shift;
    return (0, $self->loc("Permission Denied")) unless $self->CurrentUserCanSee;
    my ($ok, $msg) = $self->SUPER::Delete(@_);
    return ($ok, $self->loc("Authentication token revoked.")) if $ok;
    return ($ok, $msg);
}

=head2 UpdateLastUsed

Sets the "last used" time, without touching "last updated".

To avoid a database write on every request, the time is only written when
it is unset or at least C<$RT::AuthToken::LAST_USED_GRANULARITY> seconds
(default 60) away from now. When the write is skipped this returns true.

=cut

sub UpdateLastUsed {
    my $self = shift;

    # Read with __Value, like the __Set below, to skip the ACL check on
    # this per-request path. Diff is undef when LastUsed is unset. abs() so
    # that a LastUsed in the future (e.g. after the clock was set back) is
    # corrected rather than left alone until now catches up.
    my $last_used = RT::Date->new( $self->CurrentUser );
    $last_used->Set( Format => 'sql', Value => $self->__Value('LastUsed') );
    my $age = $last_used->Diff;
    return 1 if defined $age && abs($age) < $LAST_USED_GRANULARITY;

    my $now = RT::Date->new( $self->CurrentUser );
    $now->SetToNow;
    return $self->__Set(
        Field => 'LastUsed',
        Value => $now->ISO,
    );
}

=head2 ParseAuthString AUTHSTRING

Class method that takes as input an authstring and provides a list of
(user id, token, token id) on success, or the empty list on failure.

Two formats are accepted:

=over 4

=item C<2-E<lt>user idE<gt>-E<lt>token idE<gt>-E<lt>tokenE<gt>>

The current format. The token id names the C<AuthTokens> row,
so only that row has to be checked.

=item C<1-E<lt>user idE<gt>-E<lt>tokenE<gt>>

Created by older versions of RT. It does not name a row, so the token id
in the returned list is C<undef>, and every token the user owns may have
to be checked.

=back

=cut

sub ParseAuthString {
    my $class = shift;
    my $input = shift;

    return unless defined $input;

    $input =~ s/^([0-9]+)-// or return;
    my $version = $1;

    if ($version == 1) {
        my ($user_id, $token) = $input =~ /^([0-9]+)-([0-9a-f]{32})$/i
            or return;
        return ($user_id, $token, undef);
    }
    elsif ($version == 2) {
        my ($user_id, $token_id, $token) = $input =~ /^([0-9]+)-([0-9]+)-([0-9a-f]{32})$/i
            or return;
        return ($user_id, $token, $token_id);
    }

    return;
}

=head2 IsToken

Analogous to L<RT::User/IsPassword>, without all of the legacy password
forms. Returns true if VALUE is this token's secret and the token has not
expired.

Tokens are stored as C<!sha256!> followed by the hex SHA-256 digest of the
secret. Tokens stored by older versions of RT as bcrypt hashes are still
accepted, and are rewritten in the SHA-256 form the first time they are
successfully checked.

=cut

sub IsToken {
    my $self = shift;
    my $value = shift;

    # check if token has expired
    if ( my $expires = $self->__Value('Expires') ) {
        my $expiresObj = RT::Date->new( $self->CurrentUser );
        my $nowObj     = RT::Date->new( $self->CurrentUser );

        $expiresObj->Set( Format => 'sql', Value => $expires );
        $nowObj->SetToNow();

        if ( $expiresObj->Unix < $nowObj->Unix ) {
            $RT::Logger->debug("Auth Token has expired.");
            return 0;
        }
    }

    my $stored = $self->__Value('Token');

    # Stored tokens have the form !method!...
    my (undef, $method, @rest) = split /!/, $stored;
    $method //= '';
    if ($method eq "sha256") {
        my $digest = $self->_CryptToken_sha256_hex($value);

        # A well-formed stored digest is always 64 hex characters;
        # constant_time_eq dies on a length mismatch, so reject a
        # malformed row up front. Its length is not secret.
        return 0 unless defined $rest[0] && length $rest[0] == length $digest;
        return RT::Util::constant_time_eq( $digest, $rest[0] ) ? 1 : 0;
    }
    elsif ($method eq "bcrypt") {
        return 0 unless RT::Util::constant_time_eq(
            $self->_CryptToken_bcrypt($value, @rest),
            $stored,
        );
    }
    else {
        $RT::Logger->warn("Unknown hash method $method");
        return 0;
    }

    # A valid legacy bcrypt token: rewrite it as SHA-256, whatever its cost,
    # so later checks skip bcrypt entirely.
    $self->_Set( Field => 'Token', Value => $self->_CryptToken($value) );
    return 1;
}

=head2 TokenForSecret Owner => USERID, Id => TOKENID, Secret => SECRET

Class method that returns the L<RT::AuthToken>, loaded as the system user,
whose secret is SECRET and which belongs to Owner and has not expired, or
nothing if there is none. Id is the token id from a version 2 auth string;
leave it undefined for a version 1 auth string, which doesn't name a row.

=cut

sub TokenForSecret {
    my $class = shift;
    my %args  = (
        Owner  => undef,
        Id     => undef,
        Secret => undef,
        @_,
    );

    if ( defined $args{Id} ) {
        my $token = RT::AuthToken->new( RT->SystemUser );
        $token->Load( $args{Id} );
        if ( $token->Id && $token->Owner == $args{Owner} ) {
            return $token->IsToken( $args{Secret} ) ? $token : ();
        }

        # Hash and compare anyway, so that a missing token id or one owned
        # by someone else costs the same as a wrong secret.
        RT::Util::constant_time_eq( $class->_CryptToken_sha256_hex( $args{Secret} ), '0' x 64 );
        return;
    }

    # Tokens stored as SHA-256 are unsalted, so find a migrated token by its
    # digest. Only if none matches, try the tokens still stored as bcrypt,
    # each of which costs a bcrypt check.
    for my $limit (
        [ OPERATOR => '=',          VALUE => $class->_CryptToken( $args{Secret} ) ],
        [ OPERATOR => 'STARTSWITH', VALUE => '!bcrypt!' ],
        )
    {
        for my $token ( $class->_OwnerTokens( $args{Owner}, @$limit ) ) {
            return $token if $token->IsToken( $args{Secret} );
        }
    }
    return;
}

sub _OwnerTokens {
    my $class = shift;
    my $owner = shift;

    my $tokens = RT::AuthTokens->new( RT->SystemUser );
    $tokens->LimitOwner( VALUE => $owner );
    $tokens->Limit( FIELD => 'Token', @_ );
    return @{ $tokens->ItemsArrayRef };
}

=head2 LastUsedObj

L</LastUsed> as an L<RT::Date> object.

=cut

sub LastUsedObj {
    my $self = shift;
    my $date = RT::Date->new($self->CurrentUser);
    $date->Set(Format => 'sql', Value => $self->LastUsed);
    return $date;
}

=head2 ExpiresObj

L</Expires> as an L<RT::Date> object.

=cut

sub ExpiresObj {
    my $self = shift;
    my $date = RT::Date->new($self->CurrentUser);
    $date->Set(Format => 'sql', Value => $self->Expires)
        if $self->Expires;
    return $date;
}

=head1 PRIVATE METHODS

Documented for internal use only, do not call these from outside
RT::AuthToken itself.

=head2 _Set

Checks if the current user can I<ManageAuthTokens> before calling
C<SUPER::_Set>.

=cut

sub _Set {
    my $self = shift;
    my %args = (
        Field => undef,
        Value => undef,
        @_
    );

    return (0, $self->loc("Permission Denied"))
        unless $self->CurrentUserCanSee;

    return $self->SUPER::_Set(@_);
}

=head2 _Value

Checks L</CurrentUserCanSee> before calling C<SUPER::_Value>.

=cut

sub _Value {
    my $self = shift;
    return unless $self->CurrentUserCanSee;
    return $self->SUPER::_Value(@_);
}

=head2 _GenerateToken

Generates an unpredictable auth token

=cut

sub _GenerateToken {
    my $class = shift;
    return RT::Util::random_hex(32);
}

=head2 _BuildAuthString USERID, TOKEN, TOKENID

Takes a user id, token and token id and provides a version 2 authstring
for use in place of a (username, password) combo. See L</ParseAuthString>
for the format.

=cut

sub _BuildAuthString {
    my $self     = shift;
    my $userid   = shift;
    my $token    = shift;
    my $token_id = shift;

    return join '-', 2, $userid, $token_id, $token;
}

# Only used to verify legacy bcrypt rows; see IsToken.
sub _CryptToken_bcrypt {
    my $self = shift;
    return $self->CurrentUser->UserObj->_GeneratePassword_bcrypt(@_);
}

sub _CryptToken_sha256_hex {
    my $self  = shift;
    my $value = shift;

    # No salt and no key stretching: a token is 128 random bits, so it can't
    # be guessed or found in a precomputed table, and a slow hash adds nothing.
    return Digest::SHA::sha256_hex( Encode::encode( 'UTF-8', $value ) );
}

sub _CryptToken {
    my $self  = shift;
    my $value = shift;
    return join '!', '', 'sha256', $self->_CryptToken_sha256_hex($value);
}

sub Table { "AuthTokens" }

sub _CoreAccessible {
    {
        id            => { read => 1, type => 'int(11)',        default => '' },
        Owner         => { read => 1, type => 'int(11)',        default => '0' },
        Token         => { read => 1, sql_type => 12, length => 256, is_blob => 0, is_numeric => 0, type => 'varchar(256)', default => ''},
        Description   => { read => 1, type => 'varchar(255)',   default => '',  write => 1 },
        LastUsed      => { read => 1, type => 'datetime',       default => '',  write => 1 },
        Creator       => { read => 1, type => 'int(11)',        default => '0', auto => 1 },
        Created       => { read => 1, type => 'datetime',       default => '',  auto => 1 },
        LastUpdatedBy => { read => 1, type => 'int(11)',        default => '0', auto => 1 },
        LastUpdated   => { read => 1, type => 'datetime',       default => '',  auto => 1 },
        Expires       => { read => 1, type => 'datetime',       default => '',  auto => 1 },
    }
}

RT::Base->_ImportOverlays();

1;
