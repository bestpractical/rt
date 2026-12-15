use strict;
use warnings;

use RT::Test tests => undef;
use Test::Warn;

use RT::AuthToken;
use RT::Authen::Token;

diag 'Auth string formats';
{
    my $secret = 'a' x 32;
    is_deeply( [ RT::AuthToken->ParseAuthString("1-14-$secret") ], [ 14, $secret ], 'Parses an auth string' );
    for my $bad (
        "2-14-$secret",         "7-14-$secret", "1-14-7-$secret", "1-x-$secret",
        "1-14-" . ( 'a' x 31 ), "14-$secret",   ''
        )
    {
        is_deeply( [ RT::AuthToken->ParseAuthString($bad) ], [], "Rejects '$bad'" );
    }
}

my $user = RT::Test->load_or_create_user(
    Name         => 'token-user',
    EmailAddress => 'token-user@example.com',
);
ok( $user->Id, 'Created token-user' );

my $other = RT::Test->load_or_create_user(
    Name         => 'other-token-user',
    EmailAddress => 'other-token-user@example.com',
);
ok( $other->Id, 'Created other-token-user' );

my $bcrypt_calls = 0;
{
    no warnings 'redefine';
    my $orig = \&RT::AuthToken::_CryptToken_bcrypt;
    *RT::AuthToken::_CryptToken_bcrypt = sub { $bcrypt_calls++; return $orig->(@_) };
}

my $last_used_writes = 0;
{
    no warnings qw(redefine prototype);
    my $orig = RT::AuthToken->can('__Set');
    *RT::AuthToken::__Set = sub {
        my ( $self, %args ) = @_;
        $last_used_writes++ if $args{Field} eq 'LastUsed';
        return $orig->(@_);
    };
}

sub create_token {
    my %args  = @_;
    my $token = RT::AuthToken->new( RT->SystemUser );
    my ( $id, $msg, $authstring ) = $token->Create(
        Owner       => $user->Id,
        Description => 'test token',
        %args,
    );
    ok( $id, "Created auth token: $msg" );
    my ( undef, $secret ) = RT::AuthToken->ParseAuthString($authstring);
    ok( $secret, 'Authstring parses to a secret' );
    return ( $token, $authstring, $secret );
}

sub auth_string { return join '-', 1, @_ }

sub other_secret {
    my $secret = shift;
    return ( $secret eq 'f' x 32 ? '0' : 'f' ) x 32;
}

sub bcrypt_token {
    my ( $token, $secret ) = @_;
    my $bcrypt = $token->_CryptToken_bcrypt($secret);
    my ( $ok, $msg ) = $token->__Set( Field => 'Token', Value => $bcrypt );
    ok( $ok, 'Stored the token as bcrypt, as older RT did' );
    return $bcrypt;
}

sub stored_token {
    my ( $id, $field ) = @_;
    my $token = RT::AuthToken->new( RT->SystemUser );
    $token->Load($id);
    return $token->__Value( $field // 'Token' );
}

sub auth_ok {
    my ( $authstring, $name, $as_user ) = @_;
    my ( $user_obj, $token ) = RT::Authen::Token->UserForAuthString( $authstring, $as_user );
    return ok( $user_obj && $token && $user_obj->Id == $user->Id, $name );
}

sub auth_fails {
    my ( $authstring, $name, $as_user ) = @_;
    my @result = RT::Authen::Token->UserForAuthString( $authstring, $as_user );
    return is( scalar @result, 0, $name );
}

diag 'New tokens are stored as SHA-256';
{
    $bcrypt_calls = 0;
    my ( $token, $authstring, $secret ) = create_token();
    like( stored_token( $token->Id ), qr/^!sha256![0-9a-f]{64}$/, 'Stored token is a SHA-256 digest' );
    is( $authstring, auth_string( $user->Id, $secret ), 'Create returns the auth string for the secret' );

    auth_ok( $authstring, 'New token authenticates' );
    auth_ok( $authstring, 'New token authenticates with the matching user', $user->Name );
    is( $bcrypt_calls, 0, 'No bcrypt during create or authentication' );

    auth_fails( auth_string( $user->Id,  other_secret($secret) ), 'Wrong secret is rejected' );
    auth_fails( auth_string( $other->Id, $secret ), "Secret is rejected when presented as another user's" );

    auth_fails( $authstring, 'Rejected when $user names a different user', $other->Name );

    my ( $ok, $msg ) = $user->SetDisabled(1);
    ok( $ok, $msg );
    auth_fails( $authstring, 'Rejected for a disabled user' );
    ( $ok, $msg ) = $user->SetDisabled(0);
    ok( $ok, $msg );
    auth_ok( $authstring, 'Accepted again once the user is enabled' );

    $token->__Set( Field => 'Expires', Value => '2000-01-01 00:00:00' );
    auth_fails( $authstring, 'Expired token is rejected' );
    is( $bcrypt_calls, 0, 'Still no bcrypt' );

    $token->Delete;
}

diag "A user's secret only authenticates as that user";
{
    my ( $theirs, $their_authstring, $their_secret ) = create_token( Owner => $other->Id, Description => 'theirs' );

    my ($user_obj) = RT::Authen::Token->UserForAuthString($their_authstring);
    is( $user_obj && $user_obj->Id, $other->Id, "Other user's token authenticates as them" );

    auth_fails( auth_string( $user->Id, $their_secret ), "Their secret is rejected under my user id" );

    $theirs->Delete;
}

diag 'Legacy bcrypt tokens still work and stay bcrypt';
{
    my ( $token, $authstring, $secret ) = create_token();

    my $bcrypt = bcrypt_token( $token, $secret );
    like( $bcrypt, qr/^!bcrypt!/, 'Generated a bcrypt hash' );

    auth_fails( auth_string( $user->Id, other_secret($secret) ), 'Wrong secret is rejected for a bcrypt token' );
    is( stored_token( $token->Id ), $bcrypt, 'A failed check leaves the bcrypt hash alone' );

    $bcrypt_calls = 0;
    auth_ok( $authstring, 'Legacy bcrypt token authenticates' );
    is( $bcrypt_calls,              1,       'Verified with bcrypt' );
    is( stored_token( $token->Id ), $bcrypt, 'A successful check leaves the bcrypt hash alone' );

    my $cost = RT->Config->Get('BcryptCost');
    RT->Config->Set( BcryptCost => $cost + 1 );
    auth_ok( $authstring, 'Legacy bcrypt token authenticates after BcryptCost is raised' );
    like( stored_token( $token->Id ), qr/^!bcrypt!@{[ $cost + 1 ]}!/, 'Token is rehashed as bcrypt at the new cost' );
    auth_ok( $authstring, 'Rehashed token authenticates' );
    RT->Config->Set( BcryptCost => $cost );

    $token->Delete;
}

diag 'SHA-256 tokens are checked before bcrypt ones';
{
    my ( $old1, undef, $old1_secret ) = create_token();
    my ( $old2, undef, $old2_secret ) = create_token();
    my ( $new,  undef, $new_secret )  = create_token();
    bcrypt_token( $old1, $old1_secret );
    bcrypt_token( $old2, $old2_secret );
    ok( $old1->Id < $new->Id && $old2->Id < $new->Id, 'bcrypt tokens have lower ids' );

    $bcrypt_calls = 0;
    auth_ok( auth_string( $user->Id, $new_secret ), 'SHA-256 token authenticates' );
    is( $bcrypt_calls, 0, 'No bcrypt calls despite two bcrypt sibling tokens' );

    $bcrypt_calls = 0;
    auth_ok( auth_string( $user->Id, $old2_secret ), 'bcrypt sibling still authenticates' );
    is( $bcrypt_calls, 2, 'bcrypt tokens were checked in id order' );

    $_->Delete for $old1, $old2, $new;
}

diag 'Malformed stored tokens are rejected without dying';
{
    my ( $token, undef, $secret ) = create_token();
    for my $bad ( '!sha256!abc', '!bcrypt!12', '!bcrypt!99!' . ( 'a' x 53 ) ) {
        $token->__Set( Field => 'Token', Value => $bad );
        my $result;
        warning_like {
            $result = eval { $token->IsToken($secret) }
        }
        qr/Auth token #\d+ has a malformed stored value/, "Warned about $bad";
        is( $@,      '', "No exception on $bad" );
        is( $result, 0,  "$bad is rejected" );
    }
    $token->Delete;
}

diag 'LastUsed is written at most once per $LAST_USED_GRANULARITY';
{
    my $last_used = sub { stored_token( shift, 'LastUsed' ) };

    my $set_last_used = sub {
        my ( $token, $offset ) = @_;
        my $date = RT::Date->new( RT->SystemUser );
        $date->Set( Format => 'unix', Value => time + $offset );
        $token->__Set( Field => 'LastUsed', Value => $date->ISO );
        return $date->ISO;
    };

    my ( $token, $authstring ) = create_token();
    ok( !$last_used->( $token->Id ), 'New token has no LastUsed' );

    $last_used_writes = 0;
    auth_ok( $authstring, 'First use authenticates' );
    is( $last_used_writes, 1, 'First use writes LastUsed' );
    my $first = $last_used->( $token->Id );
    ok( $first, "LastUsed is set: $first" );

    $last_used_writes = 0;
    auth_ok( $authstring, 'Second use authenticates' ) for 1 .. 3;
    is( $last_used_writes,          0,      'Uses within the granularity do not write LastUsed' );
    is( $last_used->( $token->Id ), $first, 'LastUsed is unchanged' );

    my $past = $set_last_used->( $token, -( $RT::AuthToken::LAST_USED_GRANULARITY + 60 ) );
    $last_used_writes = 0;
    auth_ok( $authstring, 'Use after the granularity authenticates' );
    is( $last_used_writes, 1, 'Use after the granularity writes LastUsed' );
    cmp_ok( $last_used->( $token->Id ), 'gt', $past, 'LastUsed moved forward' );

    $set_last_used->( $token, 24 * 60 * 60 );
    $last_used_writes = 0;
    auth_ok( $authstring, 'Use with LastUsed in the future authenticates' );
    is( $last_used_writes, 1, 'A LastUsed in the future is corrected' );

    $token->Delete;
}

done_testing;
