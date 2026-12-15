use strict;
use warnings;
use RT::Test::REST2 tests => undef;
use Test::Deep;
#use Test::Warn;

use Data::Dumper;
my $mech = RT::Test::REST2->mech;

my $auth = RT::Test::REST2->authorization_header;

my $rest_base_path = '/REST/2.0';
my $test_user = RT::Test::REST2->user;
$test_user->PrincipalObj->RevokeRight(Right => 'ShowUserHistory');

my $user_foo = RT::Test->load_or_create_user(
    Name     => 'foo',
    RealName => 'Foo Jr III',
    EmailAddress => 'test@test.test',
    Password => 'password',
);
my $user_bar = RT::Test->load_or_create_user( Name => 'bar', RealName => 'Bar Jr III', );
my $user_baz = RT::Test->load_or_create_user( Name => 'baz' );
my $user_quuz = RT::Test->load_or_create_user( Name => 'quuz', Privileged => 0 );

$user_baz->SetDisabled(1);

my $group1 = RT::Group->new(RT->SystemUser);
$group1->CreateUserDefinedGroup(Name => 'Group 1');

my $group2 = RT::Group->new(RT->SystemUser);
$group2->CreateUserDefinedGroup(Name => 'Group 2');

my ($ok, $msg) = $group1->AddMember($user_bar->id);
($ok, $msg) = $group1->AddMember($user_foo->id);
($ok, $msg) = $group2->AddMember($user_foo->id);
($ok, $msg) = $group2->AddMember($user_quuz->id);

# user search
{
    my $user_id = $test_user->id;
    my $res = $mech->get("$rest_base_path/users", 'Authorization' => $auth );
    is($res->code, 200);
    my $content = $mech->json_response;

    my $items = delete $content->{items};
    is_deeply( $content,
               {
                   'count' => 7,
                   'total' => 7,
                   'per_page' => 20,
                   'pages' => 1,
                   'page' => 1
               });
    is(scalar(@$items), 7);
    foreach my $username (qw(foo bar quuz root test)) {
        my ($item) = grep { $_->{id} eq $username } @$items;
        like($item->{_url}, qr{$rest_base_path/user/$username$});
        is($item->{type}, 'user');
    }
    ok(not grep { $_->{id} eq 'baz' } @$items);
}


# basic user request, own user details
{
    my $user_id = $test_user->id;
    my $res = $mech->get("$rest_base_path/user/$user_id", 'Authorization' => $auth );
    is($res->code, 200);
    my $content = $mech->json_response;
    cmp_deeply(
        $content,
        superhashof({
            'Privileged' => 1,
            'Name' => 'test',
            'Disabled' => '0',
        }),'basic summary for own user ok'
    );

    my $links = $content->{_hyperlinks};
    my ($history_link) = grep { $_->{ref} eq 'history' } @$links;
    like($history_link->{_url}, qr{$rest_base_path/user/$user_id/history$});
}

# basic user request, no rights
{
    my $user_id = $user_foo->id;
    my $res = $mech->get("$rest_base_path/user/$user_id",
        'Authorization' => $auth,
    );
    is($res->code, 200);
    my $content = $mech->json_response;
    my $links = delete $content->{_hyperlinks};
    is(scalar(@$links),1, 'only 1 link, should be self');
    my ($self_link) = grep { $_->{ref} eq 'self' } @$links;
    like($self_link->{_url}, qr{$rest_base_path/user/$user_id$});
    is_deeply($content, {
        Name     => 'foo',
        RealName => 'Foo Jr III',
        EmailAddress => 'test@test.test',
        'Privileged' => 1
    }, 'basic summary for user ok, no extra fields or hyperlinks');
}

# showuserhistory authorised User with hypermedia links
$test_user->PrincipalObj->GrantRight(Right => 'ShowUserHistory');
{
    my $user_id = $user_foo->id;
    my $res = $mech->get("$rest_base_path/user/$user_id",
        'Authorization' => $auth,
    );
    is($res->code, 200);
    my $content = $mech->json_response;
    my $links = delete $content->{_hyperlinks};
    is(scalar(@$links),2);
    my @memberships_links = grep { $_->{ref} eq 'memberships' } @$links;
    is(scalar(@memberships_links), 0);
    my ($history_link) = grep { $_->{ref} eq 'history' } @$links;
    like($history_link->{_url}, qr{$rest_base_path/user/$user_id/history$});

    is_deeply($content, {
        Name     => 'foo',
        RealName => 'Foo Jr III',
        EmailAddress => 'test@test.test',
        'Privileged' => 1
    }, 'basic summary for user ok, no extra fields');
}

# useradmin authorised User with hypermedia links
$test_user->PrincipalObj->GrantRight(Right => 'AdminUsers');
$test_user->PrincipalObj->GrantRight(Right => 'AdminGroupMembership');
{
    my $user_id = $user_foo->id;
    my $res = $mech->get("$rest_base_path/user/$user_id",
        'Authorization' => $auth,
    );
    is($res->code, 200);
    my $content = $mech->json_response;

    # test hyperlinks
    my $links = delete $content->{_hyperlinks};
    is(scalar(@$links),3);
    my ($history_link) = grep { $_->{ref} eq 'history' } @$links;
    like($history_link->{_url}, qr{$rest_base_path/user/$user_id/history$});
    my @memberships_links = grep { $_->{ref} eq 'memberships' } @$links;
    is(scalar(@memberships_links), 1);
    like($memberships_links[0]->{_url}, qr{$rest_base_path/user/$user_id/groups$});
    my ($self_link) = grep { $_->{ref} eq 'self' } @$links;
    like($self_link->{_url}, qr{$rest_base_path/user/$user_id$});

    cmp_deeply($content,
        superhashof({
            'RealName' => 'Foo Jr III',
            'Privileged' => 1,
            'Memberships' => [],
            'Disabled' => '0',
            'Name' => 'foo',
            'EmailAddress' => 'test@test.test',
            'CustomFields' => []
        })
    );
}

diag "Test searching users based on custom field value";
{
    my $cf = RT::CustomField->new( RT->SystemUser );
    ok( $cf, "Have a CustomField object" );

    my ( $id, $msg ) = $cf->Create(
        Name        => 'Department',
        Description => 'A Testing custom field',
        Type        => 'Freeform',
        MaxValues   => 1,
        LookupType  => RT::User->CustomFieldLookupType,
    );
    ok( $id,                                                 'User custom field correctly created' );
    ok( $cf->AddToObject( RT::User->new( RT->SystemUser ) ), 'applied Testing CF globally' );

    $test_user->PrincipalObj->GrantRight( Right => 'SeeCustomField' );

    ( my $ret, $msg ) = $user_foo->AddCustomFieldValue( Field => 'Department', Value => 'HR' );
    ok( $ret, "Added Dapartment custom field value to user_foo" );

    my $payload = [
        {   "field"    => "CustomField.{Department}",
            "value"    => "HR",
            "operator" => "="
        }
    ];

    my $res = $mech->post_json( "$rest_base_path/users/", $payload, 'Authorization' => $auth, );
    is( $res->code, 200 );
    my $content = $mech->json_response;
    is( $content->{'count'},            1,     "Found one user" );
    is( $content->{'items'}[0]->{'id'}, 'foo', "Found foo user" );
}

diag "Test searching privileged/unprivileged users";
{
    my $payload = [
        {   "field"    => 'Name',
            "value"    => "bar",
            "operator" => "="
        },
        {   "field"    => 'Name',
            "value"    => "quuz",
            "operator" => "="
        },
    ];

    my $res = $mech->post_json( "$rest_base_path/users", $payload, 'Authorization' => $auth, );
    is( $res->code, 200 );
    my $content = $mech->json_response;
    is( $content->{'count'},            2,     "Found two users" );
    is( $content->{'items'}[0]->{'id'}, 'bar', "Found bar user" );
    is( $content->{'items'}[1]->{'id'}, 'quuz', "Found quuz user" );

    $res = $mech->post_json( "$rest_base_path/users/privileged", $payload, 'Authorization' => $auth, );
    is( $res->code, 200 );
    $content = $mech->json_response;
    is( $content->{'count'},            1,     "Found one user" );
    is( $content->{'items'}[0]->{'id'}, 'bar', "Found bar user" );

    $res = $mech->post_json( "$rest_base_path/users/unprivileged", $payload, 'Authorization' => $auth, );
    is( $res->code, 200 );
    $content = $mech->json_response;
    is( $content->{'count'},            1,     "Found one user" );
    is( $content->{'items'}[0]->{'id'}, 'quuz', "Found quuz user" );
}

# Auth token authentication
{
    my $token = RT::AuthToken->new( RT->SystemUser );
    my ( $id, $msg, $authstring ) = $token->Create( Owner => $test_user->Id, Description => 'REST2 test token' );
    ok( $id, "Created auth token: $msg" );

    my $wrong = join '-', 1, $test_user->Id, '0' x 32;
    for my $case ( [ 'Valid token', $authstring, 200 ], [ 'Wrong secret', $wrong, 401 ] ) {
        my ( $name, $string, $code ) = @$case;
        my $res = $mech->get( "$rest_base_path/rt", 'Authorization' => "token $string" );
        is( $res->code, $code, "$name in Authorization header: $code" );
        $res = $mech->get("$rest_base_path/rt?token=$string");
        is( $res->code, $code, "$name in token parameter: $code" );
    }
}

$test_user->PrincipalObj->RevokeRight( Right => $_ ) for qw/SeeCustomField ShowUserHistory AdminUsers/;

done_testing;
