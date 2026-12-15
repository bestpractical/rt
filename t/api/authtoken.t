use strict;
use warnings;

use RT::Test tests => undef;

use RT::AuthToken;
use RT::Authen::Token;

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

# Count calls to the bcrypt token hash so we can prove when it is skipped.
my $bcrypt_calls = 0;
{
    no warnings 'redefine';
    my $orig = \&RT::AuthToken::_CryptToken_bcrypt;
    *RT::AuthToken::_CryptToken_bcrypt = sub { $bcrypt_calls++; return $orig->(@_) };
}

sub create_token {
    my %args = @_;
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

diag 'Auth string versions';
{
    my $secret = 'a' x 32;
    is_deeply( [ RT::AuthToken->ParseAuthString("1-14-$secret") ], [ 14, $secret ], 'Parses a v1 string' );
    for my $bad ( "2-14-$secret", "7-14-$secret", "14-$secret" ) {
        is_deeply( [ RT::AuthToken->ParseAuthString($bad) ], [], "Rejects $bad" );
    }
}

sub stored_token {
    my $id    = shift;
    my $token = RT::AuthToken->new( RT->SystemUser );
    $token->Load($id);
    return $token->__Value('Token');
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

    auth_ok( $authstring, 'New token authenticates' );
    auth_ok( $authstring, 'New token authenticates with the matching user', $user->Name );
    is( $bcrypt_calls, 0, 'No bcrypt during create or authentication' );

    my $wrong = RT::AuthToken->_BuildAuthString( $user->Id, 'f' x 32 );
    $wrong = RT::AuthToken->_BuildAuthString( $user->Id, '0' x 32 ) if $wrong eq $authstring;
    auth_fails( $wrong, 'Wrong secret is rejected' );

    auth_fails( RT::AuthToken->_BuildAuthString( $other->Id, $secret ),
        "Secret is rejected when presented as another user's" );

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

diag 'Legacy bcrypt tokens still work and are migrated on first use';
{
    my ( $token, $authstring, $secret ) = create_token();

    my $bcrypt = $token->_CryptToken_bcrypt($secret);
    like( $bcrypt, qr/^!bcrypt!/, 'Generated a bcrypt hash' );
    my ( $ok, $msg ) = $token->__Set( Field => 'Token', Value => $bcrypt );
    ok( $ok, 'Stored the token as bcrypt, as older RT did' );

    my $wrong = RT::AuthToken->_BuildAuthString( $user->Id, ( $secret eq 'f' x 32 ? '0' : 'f' ) x 32 );
    auth_fails( $wrong, 'Wrong secret is rejected for a bcrypt token' );
    is( stored_token( $token->Id ), $bcrypt, 'A failed check leaves the bcrypt hash alone' );

    $bcrypt_calls = 0;
    auth_ok( $authstring, 'Legacy bcrypt token authenticates' );
    is( $bcrypt_calls, 1, 'First use verified with bcrypt' );
    like( stored_token( $token->Id ), qr/^!sha256![0-9a-f]{64}$/, 'Token migrated to SHA-256' );

    $bcrypt_calls = 0;
    auth_ok( $authstring, 'Migrated token still authenticates' );
    is( $bcrypt_calls, 0, 'Second use did not call bcrypt' );

    $token->Delete;
}

diag 'Malformed stored digests are rejected without dying';
{
    my ( $token, $authstring ) = create_token();
    $token->__Set( Field => 'Token', Value => '!sha256!abc' );
    my @result = eval { RT::Authen::Token->UserForAuthString($authstring) };
    is( $@, '', 'No exception on a truncated digest' );
    is( scalar @result, 0, 'Truncated digest is rejected' );
    $token->Delete;
}

done_testing;
