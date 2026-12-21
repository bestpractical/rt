use strict;
use warnings;
use RT::Test::REST2 tests => undef;

use RT::AuthToken;

my $mech = RT::Test::REST2->mech;
my $user = RT::Test::REST2->user;
my $rest_base_path = '/REST/2.0';

my $token = RT::AuthToken->new( RT->SystemUser );
my ( $id, $msg, $authstring ) = $token->Create(
    Owner       => $user->Id,
    Description => 'REST2 test token',
);
ok( $id, "Created auth token: $msg" );
like( $authstring, qr/^2-\d+-\d+-[0-9a-f]{32}$/, 'Got a v2 auth string' );

my ( undef, $secret ) = RT::AuthToken->ParseAuthString($authstring);
my $v1    = join '-', 1, $user->Id, $secret;
my $wrong = join '-', 2, $user->Id, $token->Id, '0' x 32;

for my $case (
    [ 'v2',           $authstring, 200 ],
    [ 'v1',           $v1,         200 ],
    [ 'wrong secret', $wrong,      401 ],
    )
{
    my ( $name, $string, $code ) = @$case;
    my $res = $mech->get( "$rest_base_path/rt", 'Authorization' => "token $string" );
    is( $res->code, $code, "$name Authorization header: $code" );
    $res = $mech->get("$rest_base_path/rt?token=$string");
    is( $res->code, $code, "$name ?token=: $code" );
}

done_testing;
