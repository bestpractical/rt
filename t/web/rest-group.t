use strict;
use warnings;
use RT::Test tests => undef;

my $group_foo = RT::Group->new($RT::SystemUser);
$group_foo->CreateUserDefinedGroup( Name => 'foo' );

my $group_bar = RT::Group->new($RT::SystemUser);
$group_bar->CreateUserDefinedGroup( Name => 'bar' );

my $group_baz = RT::Group->new($RT::SystemUser);
$group_baz->CreateUserDefinedGroup( Name => 'baz' );
$group_baz->SetDisabled(1);

my ( $baseurl, $m ) = RT::Test->started_ok;

ok( $m->login, 'logged in' );

search_groups_ok(
    { query => 'id = ' . $group_foo->id },
    [ $group_foo->id . ': foo' ],
    'search by id'
);

search_groups_ok(
    {
        query  => 'Name = ' . $group_foo->Name,
        format => 's',
        fields => 'id,name',
    },
    [ "id\tName", $group_foo->id . "\tfoo" ],
    'search by name with customized fields'
);

search_groups_ok(
    { query => 'foo = 3' },
    ['Invalid field specification: foo'],
    'invalid field'
);

search_groups_ok(
    { query => 'Domain = SystemInternal' },
    ['Invalid field specification: Domain'],
    'Domain is not a searchable field'
);

search_groups_ok(
    { query => 'Domain != UserDefined' },
    ['Invalid field specification: Domain'],
    'Domain is not searchable with a negated operator either'
);

search_groups_ok(
    { query => 'Instance != 0' },
    ['Invalid field specification: Instance'],
    'Instance is not a searchable field'
);

search_groups_ok(
    { query => 'id foo 3' },
    ['Invalid operator specification: foo'],
    'invalid op'
);

search_groups_ok(
    { query => '', orderby => 'id' },
    [ $group_foo->id . ': foo', $group_bar->id . ': bar', ],
    'order by id'
);

search_groups_ok(
    { query => '', orderby => 'name' },
    [ $group_bar->id . ': bar', $group_foo->id . ': foo' ],
    'order by name'
);

search_groups_ok(
    { query => '', orderby => '+name' },
    [ $group_bar->id . ': bar', $group_foo->id . ': foo' ],
    'order by +name'
);

search_groups_ok(
    { query => '', orderby => '-name' },
    [ $group_foo->id . ': foo', $group_bar->id . ': bar' ],
    'order by -name'
);

search_groups_ok(
    { query => 'Disabled = 0', orderby => 'id' },
    [ $group_foo->id . ': foo', $group_bar->id . ': bar' ],
    'enabled groups'
);

search_groups_ok(
    { query => 'Disabled = 1', orderby => 'id' },
    [ $group_baz->id . ': baz' ],
    'disabled groups'
);

my $norights = RT::Test->load_or_create_user(
    Name     => 'norights',
    Password => 'password'
);

my $hidden = RT::Group->new( RT->SystemUser );
$hidden->CreateUserDefinedGroup(
    Name        => 'HiddenTeam',
    Description => 'Secret internal team',
);
my $hid = $hidden->id;

my $group_cf = RT::CustomField->new( RT->SystemUser );
$group_cf->Create(
    Name       => 'GroupSecrecy',
    Type       => 'Freeform',
    MaxValues  => 1,
    LookupType => RT::Group->CustomFieldLookupType,
);
$group_cf->AddToObject($hidden);

my $member = RT::Test->load_or_create_user(
    Name         => 'insider',
    RealName     => 'Ingrid Insider',
    EmailAddress => 'ingrid@example.com',
);
$hidden->AddMember( $member->PrincipalId );

my $admingroup = RT::Test->load_or_create_user(
    Name     => 'admingroup',
    Password => 'password'
);
$admingroup->PrincipalObj->GrantRight( Right => 'AdminGroup' );

my $staff = RT::Test->load_or_create_user(
    Name     => 'staff',
    Password => 'password'
);
$staff->PrincipalObj->GrantRight( Right => $_ )
    for qw(SeeGroup AdminGroup SeeCustomField);

my $groups = RT::Groups->new( RT->SystemUser );
$groups->FindAllRows;
$groups->UnLimit;
$groups->OrderByCols( { FIELD => 'id', ORDER => 'DESC' } );
my $missing = $groups->First->id + 1;

diag "a name lookup does not say whether the group exists";

{
    my $taken  = show( norights => 'group/HiddenTeam' );
    my $unused = show( norights => 'group/UnusedTeam' );

    $taken->content_like( qr/No group named HiddenTeam exists/,
        'a group the user can not see has no such name' );
    $unused->content_like( qr/No group named UnusedTeam exists/,
        'an unused name has no such name' );
    $taken->content_unlike( qr/Can't call method/,
        'the lookup does not leak an internal error' );

    my @bodies
        = map { my $c = $_->content; $c =~ s/HiddenTeam|UnusedTeam/NAME/g; $c }
        $taken, $unused;
    is( $bodies[0], $bodies[1],
        'the two responses differ only in the name echoed back' );
}

diag "a user without SeeGroup can not read a group";

{
    my $agent = show( norights => "group/$hid" );
    $agent->content_like( qr/not allowed to display group $hid/,
        'showing a group is refused' );
    $agent->content_lacks( 'HiddenTeam', 'name is not disclosed' );
    $agent->content_lacks( 'Secret internal team',
        'description is not disclosed' );

    $agent = show( norights => "group/$hid", fields => 'members' );
    $agent->content_like( qr/not allowed to display group $hid/,
        'requesting members is refused' );
    $agent->content_lacks( 'Ingrid Insider', 'member name is not disclosed' );
    $agent->content_lacks( 'ingrid@example.com',
        'member email address is not disclosed' );

    $agent = show( norights => "group/$hid/customfields" );
    $agent->content_like( qr/not allowed to display group $hid/,
        'group custom fields are refused' );
}

diag "a missing group is still reported as missing";

show( norights => "group/$missing" )
    ->content_like( qr/Group $missing does not exist/,
    'a missing group is reported as such' );

diag "the edit path does not say whether a field value is right";

{
    my $right = edit( norights => "id: group/$hid\nName: HiddenTeam\n" );
    my $wrong = edit( norights => "id: group/$hid\nName: NotTheName\n" );

    $right->content_like( qr/not allowed to modify group $hid/,
        'submitting the current name is refused' );
    $wrong->content_like( qr/not allowed to modify group $hid/,
        'submitting a different name is refused' );
    is( $right->content, $wrong->content,
        'a correct and an incorrect guess are indistinguishable' );
}

diag "AdminGroup without SeeGroup can modify but not read, as in REST2";

{
    edit( admingroup => "id: group/$hid\nDescription: Updated by admin\n" )
        ->content_like( qr/updated/, 'AdminGroup without SeeGroup can edit' );

    my $check = RT::Group->new( RT->SystemUser );
    $check->Load($hid);
    is( $check->Description, 'Updated by admin', 'description was written' );

    my $agent = show( admingroup => "group/$hid" );
    $agent->content_like( qr/not allowed to display group $hid/,
        'the same user still can not read the group' );
    $agent->content_lacks( 'HiddenTeam', 'name is not disclosed to them' );
}

diag "SeeGroup still grants the access it always did";

{
    my $agent = show( staff => "group/$hid" );
    $agent->content_like( qr/^Name: HiddenTeam$/m, 'name is shown' );
    $agent->content_like( qr/^Description: Updated by admin$/m,
        'description is shown' );

    show( staff => "group/$hid", fields => 'members' )
        ->content_contains( 'Ingrid Insider <ingrid@example.com>',
        'members are shown' );

    show( staff => "group/$hid/customfields" )
        ->content_contains( 'GroupSecrecy', 'custom fields are shown' );

    show( staff => 'group/HiddenTeam' )
        ->content_like( qr/^Name: HiddenTeam$/m,
        'looking the group up by name works' );

    edit( staff => "id: group/$hid\nDescription: Updated by staff\n" )
        ->content_like( qr/updated/, 'SeeGroup and AdminGroup can still edit' );

    my $check = RT::Group->new( RT->SystemUser );
    $check->Load($hid);
    is( $check->Description, 'Updated by staff', 'description was written' );
}

diag "role and SystemInternal groups are off limits to the group forms, even for root";

{
    my $secret = RT::Queue->new( RT->SystemUser );
    my ( $secret_id, $secret_msg ) = $secret->Create( Name => 'Secret' );
    ok( $secret_id, "Created a queue to take a role group from: $secret_msg" );

    my $role_group = RT::Group->new( RT->SystemUser );
    $role_group->LoadRoleGroup( Object => $secret, Name => 'AdminCc' );
    ok( $role_group->Id, 'Loaded the AdminCc role group of that queue' );
    my $role_id = $role_group->Id;

    my $internal = RT::Group->new( RT->SystemUser );
    $internal->LoadSystemInternalGroup('Privileged');
    ok( $internal->Id, 'Loaded the Privileged group' );
    my $internal_id = $internal->Id;

    my $no_role_group = qr/# Group $role_id does not exist\./;
    my $no_internal   = qr/# Group $internal_id does not exist\./;

    show( root => "group/$role_id" )
        ->content_like( $no_role_group, 'Role group is not shown' );
    show( root => "group/$role_id/customfields" )
        ->content_like( $no_role_group, 'Role group custom fields are not shown' );
    edit( root => "id: group/$role_id\nName: Hijacked\n" )
        ->content_like( $no_role_group, 'Role group is not renamed' );

    $role_group = RT::Group->new( RT->SystemUser );
    $role_group->LoadRoleGroup( Object => $secret, Name => 'AdminCc' );
    is( $role_group->Id, $role_id, 'Role group is still loadable by role name' );

    show( root => "group/$internal_id" )
        ->content_like( $no_internal, 'Privileged group is not shown' );
    edit( root => "id: group/$internal_id\nDisabled: 1\n" )
        ->content_like( $no_internal, 'Privileged group is not disabled' );

    $internal = RT::Group->new( RT->SystemUser );
    $internal->LoadById($internal_id);
    is( $internal->Name, 'Privileged', 'Privileged group still has its name' );
    ok( !$internal->PrincipalObj->Disabled, 'Privileged group is still enabled' );

    # Everyone rather than Privileged: RT::Groups never returns a disabled group, so a Privileged
    # lookup would pass for the wrong reason if the disable above had worked.
    show( root => 'group/Everyone' )
        ->content_like( qr/# No group named Everyone exists\./,
        'SystemInternal group is not found by name' );
    show( root => 'group/AdminCc' )
        ->content_like( qr/# No group named AdminCc exists\./,
        'Role group is not found by name' );
}

sub search_groups_ok {
    local $Test::Builder::Level = $Test::Builder::Level + 1;
    my $query    = shift;
    my $expected = shift;
    my $name     = shift || 'search groups';

    my $uri = URI->new("$baseurl/REST/1.0/search/group");
    $uri->query_form(%$query);
    $m->get_ok($uri);

    my @lines = split /\n/, $m->content;
    shift @lines;    # header
    shift @lines;    # empty line

    is_deeply( \@lines, $expected, $name );

}

# REST/1.0 prefers an existing session cookie over the posted credentials, so
# each request needs its own agent to run as the given user.
sub show {
    my ( $user, $spec, %args ) = @_;

    my $agent = RT::Test::Web->new;
    $agent->post( "$baseurl/REST/1.0/$spec",
        [ user => $user, pass => 'password', format => 's', %args ] );
    return $agent;
}

sub edit {
    my ( $user, $content ) = @_;

    my $agent = RT::Test::Web->new;
    $agent->post( "$baseurl/REST/1.0/group/edit",
        [ user => $user, pass => 'password', content => $content ],
        Content_Type => 'form-data' );
    return $agent;
}

done_testing;
