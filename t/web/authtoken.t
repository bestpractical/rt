use strict;
use warnings;

use RT::Test tests => undef;

use RT::AuthToken;

my $user = RT::Test->load_or_create_user(
    Name       => 'web-token-user',
    Password   => 'password',
    Privileged => 1,
);
ok( $user->Id, 'Created web-token-user' );

my $token = RT::AuthToken->new( RT->SystemUser );
my ( $id, $msg, $authstring ) = $token->Create(
    Owner       => $user->Id,
    Description => 'web test token',
);
ok( $id, "Created auth token: $msg" );
like( $authstring, qr/^2-\d+-\d+-[0-9a-f]{32}$/, 'Got a v2 auth string' );

my ( undef, $secret ) = RT::AuthToken->ParseAuthString($authstring);
my $v1 = join '-', 1, $user->Id, $secret;

my ( $baseurl ) = RT::Test->started_ok;

for my $case ( [ v2 => $authstring ], [ v1 => $v1 ] ) {
    my ( $name, $string ) = @$case;
    my $m = RT::Test::Web->new;
    $m->get( "$baseurl/", 'Authorization' => "token $string" );
    is( $m->status, 200, "Requested / with a $name auth string" );
    $m->title_unlike( qr/Login/, "Not sent to the login page with a $name auth string" );
    $m->content_contains( 'web-token-user', "Logged in as web-token-user with a $name auth string" );
}

{
    my $wrong = join '-', 2, $user->Id, $id, '0' x 32;
    my $m = RT::Test::Web->new;
    $m->get( "$baseurl/", 'Authorization' => "token $wrong" );
    $m->title_like( qr/Login/, 'Wrong secret is sent to the login page' );
    $m->content_lacks( 'web-token-user', 'Wrong secret does not log in' );
}

done_testing;
