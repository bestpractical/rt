use strict;
use warnings;

use RT::Test nodata => 1, tests => undef;
my ($baseurl, $m) = RT::Test->started_ok;

my $url = $m->rt_base_url;

# create user and queue {{{
my $user_obj = RT::User->new(RT->SystemUser);
my ($ok, $msg) = $user_obj->LoadOrCreateByEmail('customer@example.com');
ok($ok, 'ACL test user creation');
$user_obj->SetName('customer');
$user_obj->SetPrivileged(1);
($ok, $msg) = $user_obj->SetPassword('customer');
$user_obj->PrincipalObj->GrantRight(Right => 'ModifySelf');
my $currentuser = RT::CurrentUser->new($user_obj);

my $queue = RT::Queue->new(RT->SystemUser);
$queue->Create(Name => 'SearchQueue'.$$);

$user_obj->PrincipalObj->GrantRight(Right => $_, Object => $queue)
    for qw/SeeQueue ShowTicket OwnTicket/;

$user_obj->PrincipalObj->GrantRight(Right => $_, Object => $RT::System)
    for qw/SubscribeDashboard CreateOwnDashboard SeeOwnDashboard ModifyOwnDashboard DeleteOwnDashboard/;

ok $m->login(customer => 'customer'), "logged in";


$m->follow_link_ok( {id => 'reports-dashboard_create'});
$m->form_name('ModifyDashboard');
is_deeply([$m->current_form->find_input('Privacy')->possible_values], ["RT::User-" . $user_obj->Id], "the only selectable privacy is user");
$m->content_lacks('Delete', "Delete button hidden because we are creating");

diag 'A dashboard is named on the saved search it uses only to those who may see it';

my $alice = RT::Test->load_or_create_user( Name => 'alice', Password => 'password' );
my $bob   = RT::Test->load_or_create_user( Name => 'bob',   Password => 'password' );

RT::Test->add_rights(
    {   Principal => 'Privileged',
        Right     => [
            qw/LoadSavedSearch CreateSavedSearch ShowSavedSearches
                SeeOwnDashboard CreateOwnDashboard ModifyOwnDashboard/
        ],
    },
);

my $system = 'RT::System-' . RT->System->id;

diag 'A system saved search, used by a personal dashboard of bob and a system one';

my $search = RT::SavedSearch->new( RT->SystemUser );
( $ok, $msg ) = $search->Save(
    Privacy      => $system,
    Type         => 'Ticket',
    Name         => 'Shared tickets',
    SearchParams => {
        Query       => "Status = 'new'",
        Format      => q{'<b><a href="__WebPath__/Ticket/Display.html?id=__id__">__id__</a></b>/TITLE:#'},
        OrderBy     => 'id',
        Order       => 'ASC',
        RowsPerPage => 50,
    },
);
ok( $ok, "created a system saved search: $msg" );

my $panes = {
    body => [
        {   portlet_type => 'search',
            id           => $search->id,
            description  => 'Saved Search: Shared tickets',
            privacy      => $system,
        },
    ],
    sidebar => [],
};

my $personal = RT::Dashboard->new( RT::CurrentUser->new($bob) );
( $ok, $msg ) = $personal->Save(
    Name    => 'Bob confidential dashboard',
    Privacy => 'RT::User-' . $bob->id,
    Panes   => $panes,
);
ok( $ok, "created a personal dashboard for bob: $msg" );

my $global = RT::Dashboard->new( RT->SystemUser );
( $ok, $msg ) = $global->Save(
    Name    => 'Company wide dashboard',
    Privacy => $system,
    Panes   => $panes,
);
ok( $ok, "created a system dashboard: $msg" );

is( $search->{Attribute}->DependedOnBy->Count, 2, 'both dashboards depend on the saved search' );

my $search_url = $url . 'Search/Build.html?SavedSearchLoad=' . $system . '-SavedSearch-' . $search->id;

diag 'alice may see neither dashboard';

my $alice_m = RT::Test::Web->new;
ok( $alice_m->login( 'alice', 'password' ), 'logged in as alice' );

$alice_m->get_ok($search_url);
$alice_m->content_contains( 'Shared tickets',                     'alice loaded the saved search' );
$alice_m->content_contains( 'used in the following 2 dashboards', 'alice is told how many depend on it' );

$alice_m->content_lacks( 'Bob confidential dashboard',        'personal dashboard name is not shown' );
$alice_m->content_lacks( 'Company wide dashboard',            'system dashboard name is not shown' );
$alice_m->content_lacks( 'Dashboards/' . $personal->id . '/', 'personal dashboard is not linked' );
$alice_m->content_lacks( 'Dashboards/' . $global->id . '/',   'system dashboard is not linked' );
$alice_m->content_contains( 'Dashboard #' . $personal->id, 'personal dashboard is listed by id' );
$alice_m->content_contains( 'Dashboard #' . $global->id,   'system dashboard is listed by id' );

# A named dashboard renders as "Dashboard #17: Some name", so a bare id has no colon after it.
$alice_m->content_lacks( 'Dashboard #' . $personal->id . ':', 'the personal id carries no name' );
$alice_m->content_lacks( 'Dashboard #' . $global->id . ':',   'the system id carries no name' );

# RT::SharedSetting logs refusing bob's dashboard, and the list is rendered twice on the page.
for ( 1 .. 2 ) {
    $alice_m->next_warning_like( qr/tried to load container user/, 'refusing the personal dashboard is logged' );
}

diag 'SeeDashboard gets alice the system dashboard, and only that one';

RT::Test->add_rights( { Principal => 'Privileged', Right => ['SeeDashboard'] } );

$alice_m->get_ok($search_url);
$alice_m->content_contains( 'Dashboard #' . $global->id . ': Company wide dashboard',
    'system dashboard is named after its id' );
$alice_m->content_contains( 'Dashboards/' . $global->id . '/', 'system dashboard is linked' );

$alice_m->content_lacks( 'Bob confidential dashboard',        'personal dashboard name is still not shown' );
$alice_m->content_lacks( 'Dashboards/' . $personal->id . '/', 'personal dashboard is still not linked' );
$alice_m->content_contains( 'Dashboard #' . $personal->id, 'personal dashboard is still listed by id' );
$alice_m->content_lacks( 'Dashboard #' . $personal->id . ':', 'and still carries no name' );

for ( 1 .. 2 ) {
    $alice_m->next_warning_like( qr/tried to load container user/, 'refusing the personal dashboard is logged' );
}

diag 'bob sees his own dashboard';

my $bob_m = RT::Test::Web->new;
ok( $bob_m->login( 'bob', 'password' ), 'logged in as bob' );

$bob_m->get_ok($search_url);
$bob_m->content_contains( 'Bob confidential dashboard',        'personal dashboard name is shown' );
$bob_m->content_contains( 'Dashboards/' . $personal->id . '/', 'personal dashboard is linked' );

diag 'Only dashboards belong in the list, so anything else is skipped';

my $ticket = RT::Test->create_ticket(
    Queue   => $queue->Name,
    Subject => 'Confidential ticket subject',
);

# Created directly, since a caller-supplied attribute: link is refused.
my $link = RT::Link->new( RT->SystemUser );
( $ok, $msg ) = $link->Create(
    Type   => 'DependsOn',
    Base   => $ticket->URI,
    Target => 'attribute:' . $search->id,
);
ok( $ok, "linked a ticket to the saved search: $msg" );

is( $search->{Attribute}->DependedOnBy->Count, 3, 'the ticket depends on the search too' );

$alice_m->get_ok($search_url);
$alice_m->content_lacks( 'Confidential ticket subject',           'the ticket is not named' );
$alice_m->content_lacks( 'Ticket/Display.html?id=' . $ticket->id, 'nor linked' );
$alice_m->content_contains( 'Dashboard #' . $personal->id, 'and the dashboards are listed as before' );

for ( 1 .. 2 ) {
    $alice_m->next_warning_like( qr/tried to load container user/, 'refusing the personal dashboard is logged' );
}

my $mover        = RT::Test->load_or_create_user( Name => 'mover',        Password => 'password' );
my $mover_victim = RT::Test->load_or_create_user( Name => 'mover-victim', Password => 'password' );

# Deliberately withheld: CreateDashboard and ModifyDashboard (system dashboards)
for my $user ( $mover, $mover_victim ) {
    ok( $user->PrincipalObj->GrantRight( Object => RT->System, Right => $_ ), 'granted ' . $user->Name . " $_" )
        for qw/SeeOwnDashboard CreateOwnDashboard ModifyOwnDashboard DeleteOwnDashboard SeeDashboard
        SeeGroupDashboard CreateGroupDashboard ModifyGroupDashboard ModifySelf/;
}

my $outsiders = RT::Group->new( RT->SystemUser );
( $ok, $msg ) = $outsiders->CreateUserDefinedGroup( Name => 'Move outsiders' );
ok( $ok, "created a group the mover does not belong to: $msg" );
ok( $outsiders->AddMember( $mover_victim->PrincipalId ), 'victim is a member' );

my $insiders = RT::Group->new( RT->SystemUser );
( $ok, $msg ) = $insiders->CreateUserDefinedGroup( Name => 'Move insiders' );
ok( $ok, "created a group the mover does belong to: $msg" );
ok( $insiders->AddMember( $mover->PrincipalId ), 'mover is a member' );

my $mover_cu         = RT::CurrentUser->new($mover);
my $mover_pri        = 'RT::User-' . $mover->Id;
my $mover_victim_pri = 'RT::User-' . $mover_victim->Id;
my $outsiders_pri    = 'RT::Group-' . $outsiders->Id;
my $insiders_pri     = 'RT::Group-' . $insiders->Id;

sub container_of {
    my $id   = shift;
    my $attr = RT::Attribute->new( RT->SystemUser );
    $attr->Load($id);
    return join '-', $attr->__Value('ObjectType') // '', $attr->__Value('ObjectId') // '';
}

sub new_dashboard {
    my $dashboard = RT::Dashboard->new($mover_cu);
    my ( $ok, $msg ) = $dashboard->Save( Privacy => $mover_pri, Name => 'Mine', Panes => {} );
    ok( $ok, "created a personal dashboard: $msg" );
    return $dashboard;
}

diag 'Creating a dashboard in these containers is denied, so moving one there must be too';

my @move_logged;
{
    local $SIG{__WARN__} = sub { push @move_logged, @_ };

    for my $privacy ( $system, $mover_victim_pri, $outsiders_pri ) {
        my $dashboard = RT::Dashboard->new($mover_cu);
        my ( $ok, $msg ) = $dashboard->Save( Privacy => $privacy, Name => 'Direct', Panes => {} );
        ok( !$ok, "cannot create a dashboard in $privacy: $msg" );

        my $moved = new_dashboard();
        my $id    = $moved->Id;
        my ( $up_ok, $up_msg ) = $moved->Update( Privacy => $privacy, Name => 'Mine' );
        ok( !$up_ok, "cannot move a dashboard to $privacy: $up_msg" );
        is( container_of($id), $mover_pri, "dashboard $id is still on $mover_pri" );
    }
}

is( scalar( grep { !m{tried to load container user|Could not load object of type} } @move_logged ),
    0, 'nothing was logged except the expected refusals' );

diag 'A dashboard may still be moved where the user could have created it';

{
    my $dashboard = new_dashboard();
    my $id        = $dashboard->Id;
    my ( $ok, $msg ) = $dashboard->Update( Privacy => $insiders_pri, Name => 'Mine' );
    ok( $ok, "moved a dashboard into a group the user may create in: $msg" );
    is( container_of($id), $insiders_pri, "dashboard $id is on $insiders_pri" );

    my ( $back_ok, $back_msg ) = $dashboard->Update( Privacy => $mover_pri, Name => 'Mine' );
    ok( $back_ok, "and back to the user's own container: $back_msg" );
    is( container_of($id), $mover_pri, "dashboard $id is back on $mover_pri" );

    my ( $rename_ok, $rename_msg ) = $dashboard->Update( Privacy => $mover_pri, Name => 'Renamed' );
    ok( $rename_ok, "renaming without moving still works: $rename_msg" );
    is( $dashboard->Name, 'Renamed', 'the new name stuck' );
}

my $mover_m = RT::Test::Web->new;
ok( $mover_m->login( 'mover', 'password' ), 'mover logged in' );

# A logged-in user submitting RT's own form sends RT's own Referer, so the CSRF
# heuristics never see these requests
$mover_m->add_header( Referer => $url );

diag 'Dashboards/Modify.html must not move a dashboard into an unauthorized container';

{
    $mover_m->get_ok( $url . 'Dashboards/Modify.html?Create=1' );
    $mover_m->submit_form_ok(
        {   form_name => 'ModifyDashboard',
            fields    => { Name => 'Web dashboard' },
            button    => 'Save',
        },
        'created a dashboard through the web UI'
    );

    my ($id) = $mover_m->content =~ /name="id" value="(\d+)"/;
    ok( $id, "web dashboard id is $id" );
    is( container_of($id), $mover_pri, "dashboard $id starts on $mover_pri" );

    for my $privacy ( $system, $mover_victim_pri, $outsiders_pri ) {
        $mover_m->get_ok( $url . "Dashboards/Modify.html?id=$id&Save=1&Name=Web+dashboard&Privacy=$privacy" );
        $mover_m->content_contains( 'Permission Denied', "the move to $privacy was refused" );
        is( container_of($id), $mover_pri, "dashboard $id is still on $mover_pri" );
    }
}

my @move_server_warnings = $mover_m->get_warnings;
is( scalar( grep { !m{tried to load container user|Could not load object of type} } @move_server_warnings ),
    0, 'the server logged nothing except the expected refusals' );

done_testing;
