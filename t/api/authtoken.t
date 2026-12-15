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

# Count token collection searches, to prove version 2 auth strings load one
# row by id instead of searching the user's tokens.
my $token_searches = 0;
{
    no warnings 'redefine';
    my $orig = RT::AuthTokens->can('_DoSearch');
    *RT::AuthTokens::_DoSearch = sub { $token_searches++; return $orig->(@_) };
}

# Count writes of LastUsed, to prove repeated uses don't write it each time.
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

sub v1_string { return join '-', 1, @_ }    # user id, secret
sub v2_string { return join '-', 2, @_ }    # user id, token id, secret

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

diag 'Auth string formats';
{
    my $secret = 'a' x 32;
    is_deeply( [ RT::AuthToken->ParseAuthString("2-14-7-$secret") ], [ 14, $secret, 7 ], 'Parses a v2 string' );
    is_deeply( [ RT::AuthToken->ParseAuthString("1-14-$secret") ], [ 14, $secret, undef ], 'Parses a v1 string' );
    for my $bad ( "3-14-$secret", "7-14-$secret", "2-14-$secret", "1-14-7-$secret", "2-14-x-$secret",
        "2-14-7-" . ( 'a' x 31 ), "14-$secret", '', undef )
    {
        is_deeply( [ RT::AuthToken->ParseAuthString($bad) ], [], 'Rejects ' . ( $bad // 'undef' ) );
    }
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
    is( $authstring, join( '-', 2, $user->Id, $token->Id, $secret ), 'Create returns a v2 auth string' );

    $token_searches = 0;
    auth_ok( $authstring, 'New token authenticates' );
    auth_ok( $authstring, 'New token authenticates with the matching user', $user->Name );
    is( $bcrypt_calls,   0, 'No bcrypt during create or authentication' );
    is( $token_searches, 0, 'v2 auth string loads the token by id without searching' );

    auth_ok( v1_string( $user->Id, $secret ), 'Same token authenticates with a v1 auth string' );

    auth_fails( v2_string( $user->Id, $token->Id, other_secret($secret) ), 'Wrong secret is rejected' );
    auth_fails( v1_string( $user->Id, other_secret($secret) ), 'Wrong secret is rejected (v1)' );

    auth_fails( v2_string( $other->Id, $token->Id, $secret ),
        "Secret is rejected when presented as another user's" );
    auth_fails( v1_string( $other->Id, $secret ),
        "Secret is rejected when presented as another user's (v1)" );

    my $missing = RT::AuthToken->new( RT->SystemUser );
    my $missing_id = $token->Id + 1000;
    $missing->Load($missing_id);
    ok( !$missing->Id, "Token #$missing_id doesn't exist" );
    auth_fails( v2_string( $user->Id, $missing_id, $secret ), 'Nonexistent token id is rejected' );
    auth_fails( v2_string( $user->Id, 0, $secret ), 'Token id 0 is rejected' );

    auth_fails( $authstring, 'Rejected when $user names a different user', $other->Name );

    my ( $ok, $msg ) = $user->SetDisabled(1);
    ok( $ok, $msg );
    auth_fails( $authstring, 'Rejected for a disabled user' );
    ( $ok, $msg ) = $user->SetDisabled(0);
    ok( $ok, $msg );
    auth_ok( $authstring, 'Accepted again once the user is enabled' );

    $token->__Set( Field => 'Expires', Value => '2000-01-01 00:00:00' );
    auth_fails( $authstring, 'Expired token is rejected' );
    auth_fails( v1_string( $user->Id, $secret ), 'Expired token is rejected (v1)' );
    is( $bcrypt_calls, 0, 'Still no bcrypt' );

    $token->Delete;
}

diag "A v2 auth string can't use another user's token id";
{
    my ( $theirs, $their_authstring, $their_secret ) = create_token( Owner => $other->Id, Description => 'theirs' );

    my ( $mine, $authstring, $secret ) = create_token();

    my ( $user_obj ) = RT::Authen::Token->UserForAuthString($their_authstring);
    is( $user_obj && $user_obj->Id, $other->Id, "Other user's token authenticates as them" );

    auth_fails( v2_string( $user->Id, $theirs->Id, $their_secret ),
        "Their token id and secret are rejected under my user id" );
    auth_fails( v2_string( $user->Id, $theirs->Id, $secret ),
        "My secret is rejected with their token id" );

    $theirs->Delete;
    $mine->Delete;
}

diag 'Legacy bcrypt tokens still work and are migrated on first use';
{
    my ( $token, $authstring, $secret ) = create_token();

    my $bcrypt = bcrypt_token( $token, $secret );
    like( $bcrypt, qr/^!bcrypt!/, 'Generated a bcrypt hash' );

    # Older RT only ever handed out v1 auth strings for bcrypt tokens.
    my $v1 = v1_string( $user->Id, $secret );

    auth_fails( v1_string( $user->Id, other_secret($secret) ), 'Wrong secret is rejected for a bcrypt token' );
    is( stored_token( $token->Id ), $bcrypt, 'A failed check leaves the bcrypt hash alone' );

    $bcrypt_calls = 0;
    auth_ok( $v1, 'Legacy bcrypt token authenticates with a v1 auth string' );
    is( $bcrypt_calls, 1, 'First use verified with bcrypt' );
    like( stored_token( $token->Id ), qr/^!sha256![0-9a-f]{64}$/, 'Token migrated to SHA-256' );

    $bcrypt_calls = 0;
    auth_ok( $v1, 'Migrated token still authenticates' );
    is( $bcrypt_calls, 0, 'Second use did not call bcrypt' );

    $token->Delete;
}

diag 'v1 auth strings check SHA-256 tokens before bcrypt ones';
{
    # Create the bcrypt tokens first, so they have lower ids and would be
    # checked first in database order.
    my ( $old1, undef, $old1_secret ) = create_token();
    my ( $old2, undef, $old2_secret ) = create_token();
    my ( $new, undef, $new_secret )   = create_token();
    bcrypt_token( $old1, $old1_secret );
    bcrypt_token( $old2, $old2_secret );
    ok( $old1->Id < $new->Id && $old2->Id < $new->Id, 'bcrypt tokens have lower ids' );

    $bcrypt_calls = 0;
    auth_ok( v1_string( $user->Id, $new_secret ), 'SHA-256 token authenticates with a v1 auth string' );
    is( $bcrypt_calls, 0, 'No bcrypt calls despite two unmigrated sibling tokens' );

    $bcrypt_calls = 0;
    auth_ok( v1_string( $user->Id, $old2_secret ), 'Unmigrated sibling still authenticates' );
    ok( $bcrypt_calls >= 1, 'Unmigrated sibling was verified with bcrypt' );
    like( stored_token( $old2->Id ), qr/^!sha256!/, 'and has been migrated' );
    like( stored_token( $old1->Id ), qr/^!bcrypt!/, 'Untouched sibling is still bcrypt' );

    $_->Delete for $old1, $old2, $new;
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

diag 'LastUsed is written at most once per $LAST_USED_GRANULARITY';
{
    my $last_used = sub { stored_token( shift, 'LastUsed' ) };

    # Store LastUsed as now plus $offset seconds; returns the stored value.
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
    is( $last_used_writes, 0, 'Uses within the granularity do not write LastUsed' );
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
