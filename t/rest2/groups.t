use strict;
use warnings;
use RT::Test::REST2 tests => undef;
use Test::Deep;

my $mech = RT::Test::REST2->mech;

my $auth = RT::Test::REST2->authorization_header;

my $rest_base_path = '/REST/2.0';

my $test_user = RT::Test::REST2->user;
$test_user->PrincipalObj->GrantRight( Right => 'SuperUser' );

diag "Test searching groups based on custom field value";
{
    my $group1 = RT::Group->new( RT->SystemUser );
    $group1->CreateUserDefinedGroup( Name => 'Group 1' );

    my $group2 = RT::Group->new( RT->SystemUser );
    $group2->CreateUserDefinedGroup( Name => 'Group 2' );

    my $cf = RT::CustomField->new( RT->SystemUser );
    ok( $cf, "Have a CustomField object" );

    my ( $id, $msg ) = $cf->Create(
        Name        => 'Group Type',
        Description => 'A Testing custom field',
        Type        => 'Freeform',
        MaxValues   => 1,
        LookupType  => RT::Group->CustomFieldLookupType,
    );
    ok( $id,                                                  'Group custom field correctly created' );
    ok( $cf->AddToObject( RT::Group->new( RT->SystemUser ) ), 'applied Testing CF globally' );

    ( my $ret, $msg ) = $group1->AddCustomFieldValue( Field => 'Group Type', Value => 'Test' );
    ok( $ret, "Added Group Type custom field value 'Test' to group1" );

    my $payload = [
        {   "field" => "CustomField.{Group Type}",
            "value" => "Test",
        }
    ];

    my $res = $mech->post_json( "$rest_base_path/groups", $payload, 'Authorization' => $auth, );
    is( $res->code, 200 );
    my $content = $mech->json_response;
    is( $content->{'count'},            1,           "Found one group" );
    is( $content->{'items'}[0]->{'id'}, $group1->Id, "Found group1 group" );
}
$test_user->PrincipalObj->RevokeRight( Right => 'SuperUser' );

# The group endpoints cover user defined groups only, whatever rights the user holds.

my $general = RT::Queue->new( RT->SystemUser );
$general->Load('General');

RT::Test->add_rights(
    {   Principal => $test_user,
        Right     => [qw(SeeGroup AdminGroup AdminGroupMembership)],
    },
    {   Principal => $test_user,
        Right     => [qw(CreateTicket ShowTicket ModifyTicket)],
        Object    => $general,
    },
);

my $secret = RT::Queue->new( RT->SystemUser );
my ( $secret_id, $secret_msg ) = $secret->Create( Name => 'Secret' );
ok( $secret_id, "Created Secret queue: $secret_msg" );

my $hidden = RT::Ticket->new( RT->SystemUser );
my ( $hidden_id, undef, $hidden_msg ) = $hidden->Create(
    Queue   => $secret->Id,
    Subject => 'Confidential incident',
);
ok( $hidden_id, "Created hidden ticket #$hidden_id: $hidden_msg" );

my $admincc = RT::Group->new( RT->SystemUser );
$admincc->LoadRoleGroup( Object => $secret, Name => 'AdminCc' );
ok( $admincc->Id, 'Loaded the Secret AdminCc role group' );
RT::Test->add_rights(
    {   Principal => $admincc,
        Right     => [qw(ShowTicket ModifyTicket)],
        Object    => $secret,
    },
);

# The removal section below relies on Secret having this AdminCc.
my $watcher = RT::Test->load_or_create_user( Name => 'watcher' );
ok( $watcher->Id, 'Created a user to hold the AdminCc role' );
ok( ( $admincc->AddMember( $watcher->PrincipalObj->Id ) )[0],
    'Added them as an AdminCc of Secret' );

RT::Principal->InvalidateACLCache();
my $as_watcher = RT::Ticket->new( RT::CurrentUser->new($watcher) );
$as_watcher->Load($hidden_id);
ok( $as_watcher->CurrentUserHasRight('ShowTicket'),
    'An AdminCc of Secret can read the hidden ticket'
  );

my $owner_role = RT::Group->new( RT->SystemUser );
$owner_role->LoadRoleGroup( Object => $hidden, Name => 'Owner' );
ok( $owner_role->Id, 'Loaded the hidden ticket Owner role group' );

my $privileged = RT::Group->new( RT->SystemUser );
$privileged->LoadSystemInternalGroup('Privileged');
ok( $privileged->Id, 'Loaded the Privileged system group' );

my $acl_equivalence = RT::Group->new( RT->SystemUser );
$acl_equivalence->LoadACLEquivalenceGroup( $test_user->PrincipalObj );
ok( $acl_equivalence->Id, 'Loaded an ACLEquivalence group' );

# Give each group a transaction, so the empty history results below are meaningful.
for my $group ( $admincc, $owner_role, $privileged, $acl_equivalence ) {
    $group->SetDescription('Group with a transaction');
    ok( $group->Transactions->Count,
        'Group ' . $group->Id . ' has history to expose' );
}

sub is_404 {
    local $Test::Builder::Level = $Test::Builder::Level + 1;
    my ( $res, $name ) = @_;
    is( $res->code, 404, $name );
}

sub has_no_history {
    local $Test::Builder::Level = $Test::Builder::Level + 1;
    my ( $id, $what ) = @_;

    # History loads with LoadUserDefinedGroup, so these groups get an empty collection, not a 404.
    my $res = $mech->get( "$rest_base_path/group/$id/history",
        'Authorization' => $auth );
    is( $res->code, 200, "GET history of $what is accepted" );
    is( $mech->json_response->{count}, 0, "history of $what is empty" );
}

sub cannot_see_hidden_ticket {
    local $Test::Builder::Level = $Test::Builder::Level + 1;
    my $name = shift;
    RT::Principal->InvalidateACLCache();
    is( $mech->get( "$rest_base_path/ticket/$hidden_id",
            'Authorization' => $auth )->code,
        403, $name
      );
}

cannot_see_hidden_ticket(
    'Attacker cannot read the hidden ticket to start with');

diag "Members cannot be added to a queue role group";
{
    my $res = $mech->put_json(
        "$rest_base_path/group/" . $admincc->Id . '/members',
        [ $test_user->PrincipalObj->Id ],
        'Authorization' => $auth,
    );
    is_404( $res, 'PUT to the AdminCc role group members is not found' );

    my $check = RT::Group->new( RT->SystemUser );
    $check->LoadRoleGroup( Object => $secret, Name => 'AdminCc' );
    ok( !$check->HasMember( $test_user->PrincipalObj->Id ),
        'Attacker did not become an AdminCc of the Secret queue'
      );

    cannot_see_hidden_ticket(
        'Attacker inherited no role rights on the hidden ticket');
}

diag "Members cannot be removed from a queue role group";
{
    is_404(
        $mech->delete(
            "$rest_base_path/group/" . $admincc->Id . '/members',
            'Authorization' => $auth
        ),
        'DELETE of the AdminCc role group members is not found'
    );
    is_404(
        $mech->delete(
            "$rest_base_path/group/"
                . $admincc->Id
                . '/member/'
                . $watcher->PrincipalObj->Id,
            'Authorization' => $auth
        ),
        'DELETE of a single AdminCc role group member is not found'
    );

    ok( $admincc->HasMember( $watcher->PrincipalObj->Id ),
        'Secret queue still has its AdminCc' );
}

diag "Members cannot be added to a ticket role group";
{
    # Owner is a SingleMemberRoleGroup, so adding a member would also set the ticket Owner.
    my $res = $mech->put_json(
        "$rest_base_path/group/" . $owner_role->Id . '/members',
        [ $test_user->PrincipalObj->Id ],
        'Authorization' => $auth,
    );
    is_404( $res, 'PUT to the ticket Owner role group members is not found' );

    my $check = RT::Ticket->new( RT->SystemUser );
    $check->Load($hidden_id);
    is( $check->Owner, RT->Nobody->Id,
        'Hidden ticket is still owned by Nobody' );
}

diag "Members cannot be added to a SystemInternal group";
{
    # load_or_create_user creates privileged users by default.
    my $victim = RT::Test->load_or_create_user(
        Name         => 'victim',
        EmailAddress => 'victim@rt.example',
        Privileged   => 0,
    );
    my $victim_id = $victim->Id;
    ok( $victim_id,           'Created the victim' );
    ok( !$victim->Privileged, 'Victim starts out unprivileged' );

    my $res = $mech->put_json(
        "$rest_base_path/group/" . $privileged->Id . '/members',
        [ $victim->PrincipalObj->Id ],
        'Authorization' => $auth,
    );
    is_404( $res, 'PUT to the Privileged group members is not found' );

    my $check = RT::User->new( RT->SystemUser );
    $check->Load($victim_id);
    ok( !$check->Privileged, 'Victim is still unprivileged' );

    $res = $mech->put_json(
        "$rest_base_path/user/$victim_id/groups",
        [ $privileged->Id ],
        'Authorization' => $auth,
    );
    is( $res->code, 200, 'PUT to the user memberships endpoint is accepted' );
    is_deeply(
        $mech->json_response,
        [ 0, 'Group ' . $privileged->Id . ' not found' ],
        'The Privileged group is reported as no such group'
    );

    $check = RT::User->new( RT->SystemUser );
    $check->Load($victim_id);
    ok( !$check->Privileged,
        'Victim is still unprivileged after PUT /user/:id/groups' );
    ok( !$privileged->HasMember( $victim->PrincipalObj->Id ),
        'Privileged group gained no member' );
}

diag "Only users and user defined groups can be made members";
{
    my $outer = RT::Group->new( RT->SystemUser );
    my ( $outer_id, $outer_msg )
        = $outer->CreateUserDefinedGroup( Name => 'Outer' );
    ok( $outer_id, "Created a user defined group: $outer_msg" );

    for my $case (
        [ 'a role group'            => $admincc ],
        [ 'a SystemInternal group'  => $privileged ],
        [ 'an ACLEquivalence group' => $acl_equivalence ],
        )
    {
        my ( $what, $member ) = @$case;
        my $member_id = $member->PrincipalObj->Id;
        my $res = $mech->put_json( "$rest_base_path/group/$outer_id/members",
            [$member_id], 'Authorization' => $auth, );
        is( $res->code, 200, "PUT with $what is accepted" );
        is_deeply(
            $mech->json_response,
            ["Group $member_id not found"],
            "$what is reported as no such group"
        );
        ok( !$outer->HasMember($member_id),
            "$what was not added as a member"
          );
    }
}

diag "Role groups cannot be renamed out from under their object";
{
    my $res = $mech->put_json(
        "$rest_base_path/group/" . $admincc->Id,
        { Name => 'Hijacked' },
        'Authorization' => $auth,
    );
    is_404( $res, 'PUT to a role group is not found' );

    my $check = RT::Group->new( RT->SystemUser );
    $check->LoadRoleGroup( Object => $secret, Name => 'AdminCc' );
    is( $check->Id, $admincc->Id,
        'Secret AdminCc role group is still loadable by name' );

    # create_resource declines POST /group/:id only when the record exists, which for these
    # ids it does not, so it creates a new user defined group like POST /group.
    $res = $mech->post_json(
        "$rest_base_path/group/" . $admincc->Id,
        { Name => 'Sneaky' },
        'Authorization' => $auth,
    );
    is( $res->code, 201,
        'POST to a role group id creates a new group instead' );
    isnt( $mech->json_response->{id},
        $admincc->Id, 'The new group has its own id' );

    $check = RT::Group->new( RT->SystemUser );
    $check->LoadById( $admincc->Id );
    is( $check->Name, 'AdminCc',
        'POST to a role group id left its name alone' );
    is( $check->Domain, 'RT::Queue-Role',
        'POST to a role group id left its domain alone' );
}

diag "Groups RT depends on cannot be disabled";
{
    my $res = $mech->delete( "$rest_base_path/group/" . $privileged->Id,
        'Authorization' => $auth, );
    is_404( $res, 'DELETE of the Privileged group is not found' );

    # Load by id: LoadRoleGroup would miss a renamed role group and pass vacuously.
    my $check = RT::Group->new( RT->SystemUser );
    $check->LoadById( $privileged->Id );
    ok( !$check->PrincipalObj->Disabled,
        'Privileged group is still enabled' );

    $res = $mech->delete( "$rest_base_path/group/" . $admincc->Id,
        'Authorization' => $auth, );
    is_404( $res, 'DELETE of a role group is not found' );

    $check = RT::Group->new( RT->SystemUser );
    $check->LoadById( $admincc->Id );
    ok( !$check->PrincipalObj->Disabled,
        'Secret AdminCc role group is still enabled' );
}

diag "Non-user-defined groups are not readable";
{
    for my $case (
        [ 'a role group'            => $admincc->Id ],
        [ 'a ticket role group'     => $owner_role->Id ],
        [ 'a SystemInternal group'  => $privileged->Id ],
        [ 'an ACLEquivalence group' => $acl_equivalence->Id ],
        )
    {
        my ( $what, $id ) = @$case;
        is_404(
            $mech->get(
                "$rest_base_path/group/$id", 'Authorization' => $auth
            ),
            "GET $what is not found"
        );
        is_404(
            $mech->get(
                "$rest_base_path/group/$id/members",
                'Authorization' => $auth
            ),
            "GET members of $what is not found"
        );
        has_no_history( $id, $what );
    }

    my $readable = RT::Group->new( RT->SystemUser );
    my ( $readable_id, $readable_msg )
        = $readable->CreateUserDefinedGroup( Name => 'Readable' );
    ok( $readable_id, "Created a user defined group: $readable_msg" );
    $readable->SetDescription('Group with a transaction');

    my $res = $mech->get( "$rest_base_path/group/$readable_id/history",
        'Authorization' => $auth );
    is( $res->code, 200, 'GET history of a user defined group is accepted' );
    ok( $mech->json_response->{count},
        'history of a user defined group is not empty' );
}

diag "Non-user-defined groups are not searchable";
{
    # Earlier sections must not disable these groups: RT::Groups never returns a disabled
    # group, so the searches below would pass for the wrong reason.
    my $everyone = RT::Group->new( RT->SystemUser );
    $everyone->LoadSystemInternalGroup('Everyone');
    my $general_cc = RT::Group->new( RT->SystemUser );
    $general_cc->LoadRoleGroup( Object => $general, Name => 'Cc' );
    my %forbidden;
    for my $group ( $everyone, $general_cc, $acl_equivalence ) {
        ok( $group->Id && !$group->PrincipalObj->Disabled,
            'Group '
                . $group->Id
                . ' is enabled, so a search could return it'
          );
        $forbidden{ $group->Id } = 1;
    }

    my $searchable = RT::Group->new( RT->SystemUser );
    my ( $searchable_id, $searchable_msg )
        = $searchable->CreateUserDefinedGroup( Name => 'Searchable' );
    ok( $searchable_id,
        "Created a user defined group to find: $searchable_msg" );

    my $search = sub {
        my $query = shift;
        my $res   = $mech->post_json( "$rest_base_path/groups?per_page=100",
            $query, 'Authorization' => $auth );
        is( $res->code, 200, 'Search accepted' );
        return { map { $_->{id} => 1 } @{ $mech->json_response->{items} } };
    };

    # LimitToUserDefinedGroups is a Domain limit, which an OR-ed Domain limit, or an OR-ed
    # limit on any other field, would widen back out.
    for my $case (
        [ 'An unfiltered search' => [] ],
        [   'A search with OR-ed Domain limits' => [
                map {
                    {   field            => 'Domain',
                        operator         => '=',
                        value            => $_,
                        entry_aggregator => 'OR',
                    }
                    } qw(RT::Queue-Role SystemInternal ACLEquivalence)
            ]
        ],
        [   'A search on Instance' => [
                {   field    => 'Instance',
                    operator => '=',
                    value    => $secret->Id
                }
            ]
        ],
        [   'A search on an OR-ed Instance' => [
                {   field            => 'Instance',
                    operator         => '=',
                    value            => $secret->Id,
                    entry_aggregator => 'OR',
                }
            ]
        ],
        )
    {
        my ( $what, $query ) = @$case;
        my $found = $search->($query);
        is_deeply( [ grep { $found->{$_} } sort keys %forbidden ],
            [], "$what returns no non-user-defined groups" );
        ok( $found->{$searchable_id},
            "$what still returns the user defined groups" );
    }
}

my $group = RT::Group->new( RT->SystemUser );
my ( $group_ok, $group_msg ) = $group->CreateUserDefinedGroup( Name => 'Test Group' );
ok( $group_ok, "Created user-defined group: $group_msg" );
$group->AddMember( $test_user->PrincipalObj->Id );
$test_user->PrincipalObj->GrantRight( Right => $_, Object => $group )
    for qw(SeeGroup AdminGroup);

RT::Principal->InvalidateACLCache();

diag "Domain and Instance cannot be set on update";
{
    is( $mech->get( "$rest_base_path/ticket/$hidden_id", 'Authorization' => $auth )->code,
        403, 'The hidden ticket cannot be read to start with' );

    my $res = $mech->put_json(
        "$rest_base_path/group/" . $group->Id,
        {   Name     => 'AdminCc',
            Domain   => 'RT::Queue-Role',
            Instance => $secret->Id,
        },
        'Authorization' => $auth,
    );
    is( $res->code, 200, 'Update accepted' );

    my $updated = RT::Group->new( RT->SystemUser );
    $updated->LoadById( $group->Id );
    is( $updated->Domain,   'UserDefined', 'Group Domain unchanged' );
    is( $updated->Instance, 0,             'Group Instance unchanged' );
    is( $updated->Name, 'AdminCc', 'Group Name still writable, so renames keep working' );

    RT::Principal->InvalidateACLCache();
    is( $mech->get( "$rest_base_path/ticket/$hidden_id", 'Authorization' => $auth )->code,
        403, 'The group carries no role rights on the hidden ticket' );
}

diag "Domain and Instance cannot be set on create";
{
    $test_user->PrincipalObj->GrantRight( Right => 'AdminGroup' );

    my $res = $mech->post_json(
        "$rest_base_path/group",
        {   Name     => 'Another Group',
            Domain   => 'RT::Queue-Role',
            Instance => $secret->Id,
        },
        'Authorization' => $auth,
    );
    is( $res->code, 201, 'Group created' );

    my $made = RT::Group->new( RT->SystemUser );
    $made->LoadById( $mech->json_response->{id} );
    is( $made->Domain,   'UserDefined', 'Created group is user-defined, not a role group' );
    is( $made->Instance, 0,             'Created group has no role instance' );
}

done_testing();
