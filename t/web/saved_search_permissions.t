use strict;
use warnings;

use RT::Test tests => undef;
my $user = RT::User->new(RT->SystemUser);
ok(
    $user->Create(
        Name       => 'foo',
        Privileged => 1,
        Password   => 'foobar'
    )
);

my ( $url, $m ) = RT::Test->started_ok;
ok( $m->login, 'root logged in' );
$m->get_ok( $url . '/Search/Build.html?Query=id<100' );
$m->submit_form(
    form_name => 'BuildQuery',
    fields    => { SavedSearchDescription => 'test' },
    button    => 'SavedSearchSave',
);
$m->content_contains( q{name="SavedSearchDescription" value="test"},
    'saved test search' );
my ($id) = $m->content =~ /value="(RT::User-\d+-SavedSearch-\d+)"/;
ok( $m->login( 'foo', 'foobar', logout => 1 ), 'logged in' );
$m->get_ok( $url . "/Search/Build.html?SavedSearchLoad=$id" );

my $message = qq{Can not load saved search "$id"};
RT::Interface::Web::EscapeHTML( \$message );
$m->content_contains( $message, 'user foo can not load saved search of root' );

$m->warning_like( qr/User #\d+ tried to load container user #\d+/,
    'get warning' );

diag('Test RT System saved searches');
ok( $m->logout(), 'User foo logged out');
ok( $m->login(), 'root logged in' );
$m->get_ok( $url . '/Search/Build.html?Query=id<20' );
$m->submit_form(
    form_name => 'BuildQuery',
    fields    => { SavedSearchOwner => 'RT::System-1', SavedSearchDescription => 'Less than 20' },
    button    => 'SavedSearchSave',
);
$m->content_contains( q{name="SavedSearchDescription" value="Less than 20"}, 'Saved Less than 20 search' );
($id) = $m->content =~ /value="(RT::System-1-SavedSearch-\d+)"/;

ok( $m->login( 'foo', 'foobar', logout => 1 ), 'User foo logged in' );
$m->get_ok( $url . "/Search/Build.html?SavedSearchLoad=$id" );

$message = qq{No permission to load search};
$m->content_contains( $message, 'user foo can not load RT System system-wide searches' );

# Grant rights to display the saved search interface on Query Builder
ok($user->PrincipalObj->GrantRight(Object => RT->System, Right =>'CreateSavedSearch'),
    'Granted foo CreateSavedSearch');
ok($user->PrincipalObj->GrantRight(Object => RT->System, Right =>'LoadSavedSearch'),
    'Granted foo LoadSavedSearch');
ok($user->PrincipalObj->GrantRight(Object => RT->System, Right =>'ShowSavedSearches'),
    'Granted foo ShowSavedSearches');
$m->get_ok( $url . "/Search/Build.html?SavedSearchLoad=$id" );
$m->content_contains('Loaded saved search', 'User foo loaded RT System saved search' );

$m->get_ok( $url . "/Search/Build.html?SavedSearchLoad=$id" );
$m->content_lacks('name="SavedSearchSave"', 'Update button not shown to user foo' );
$m->content_lacks('name="SavedSearchDelete"', 'Delete button not shown to user foo' );

# Try to delete directly
$m->get_ok( $url . "/Search/Build.html?SavedSearchDelete=1&SavedSearchId=$id" );
$message = qq{No permission to delete search};
$m->content_contains( $message, 'user foo can not delete RT System saved search' );

ok($user->PrincipalObj->GrantRight(Object => RT->System, Right =>'EditSavedSearches'),
    'Granted foo EditSavedSearches');

diag('EditSavedSearches does not reach RT System saved searches');

$m->get_ok( $url . '/Search/Build.html?Query=id<10&SavedSearchSave=1'
        . '&SavedSearchOwner=RT::System-1&SavedSearchDescription=Less+than+10' );
$m->content_contains( 'Permission Denied', 'user foo can not save an RT System saved search' );
$m->content_lacks( 'RT::System-1-SavedSearch-', 'no RT System saved search was created' );

$m->get_ok( $url . "/Search/Build.html?SavedSearchLoad=$id" );
$m->content_lacks('name="SavedSearchSave"', 'Update button still not shown to user foo' );
$m->content_lacks('name="SavedSearchDelete"', 'Delete button still not shown to user foo' );

$m->get_ok( $url . "/Search/Build.html?SavedSearchDelete=1&SavedSearchId=$id" );
$message = qq{No permission to delete search};
$m->content_contains( $message, 'user foo still can not delete RT System saved search' );

ok($user->PrincipalObj->GrantRight(Object => RT->System, Right =>'SuperUser'),
    'Granted foo SuperUser');
$m->get_ok( $url . "/Search/Build.html?SavedSearchDelete=1&SavedSearchId=$id" );
$message = qq{Deleted saved search};
$m->content_contains( $message, 'user foo deleted RT System saved search' );

my $attacker = RT::Test->load_or_create_user( Name => 'attacker', Password => 'password' );
my $victim   = RT::Test->load_or_create_user( Name => 'victim',   Password => 'password' );

for my $user ( $attacker, $victim ) {
    ok(
        $user->PrincipalObj->GrantRight( Object => RT->System, Right => $_ ),
        'granted ' . $user->Name . " $_"
    ) for qw/ModifySelf CreateSavedSearch LoadSavedSearch ShowSavedSearches EditSavedSearches ShowTicket/;
}

my $attacker_privacy = 'RT::User-' . $attacker->Id;
my $victim_privacy   = 'RT::User-' . $victim->Id;

diag 'Set up the victim data an attacker should not be able to reach';

my ( $dashboard_id, $dashboard_msg ) = $victim->AddAttribute(
    Name        => 'Dashboard',
    Description => 'Victim dashboard',
    Content     => { Panes => { body => [] } },
);
ok( $dashboard_id, "created victim Dashboard attribute: $dashboard_msg" );

my $victim_search = RT::SavedSearch->new( RT::CurrentUser->new($victim) );
my ( $vs_ok, $vs_msg ) = $victim_search->Save(
    Privacy      => $victim_privacy,
    Name         => 'Victim search',
    Type         => 'Ticket',
    SearchParams => { Query => "Subject LIKE 'CONFIDENTIAL-MERGER'" },
);
ok( $vs_ok, "victim saved a private search: $vs_msg" );
my $victim_search_id = $victim_search->Id;

my $queue = RT::Test->load_or_create_queue( Name => 'Encrypted' );
my ( $encrypt_id, $encrypt_msg ) = $queue->AddAttribute( Name => 'Encrypt', Content => 1 );
ok( $encrypt_id, "created queue Encrypt attribute: $encrypt_msg" );

my $group = RT::Group->new( RT->SystemUser );
my ( $group_id, $group_msg ) = $group->CreateUserDefinedGroup( Name => 'Outsiders' );
ok( $group_id, "created group: $group_msg" );
ok( $group->AddMember( $victim->PrincipalId ), 'victim is a member' );

my $group_search = RT::SavedSearch->new( RT::CurrentUser->new($victim) );
my ( $gs_ok, $gs_msg ) = $group_search->Save(
    Privacy      => 'RT::Group-' . $group->Id,
    Name         => 'Group search',
    Type         => 'Ticket',
    SearchParams => { Query => "Subject LIKE 'GROUP-ONLY'" },
);
ok( $gs_ok, "victim saved a group search: $gs_msg" );
my $group_search_id = $group_search->Id;

# Anyone may name RT::System as their container, so only the name check guards its attributes
my ($system_dashboard) = RT::System->new( RT->SystemUser )->Attributes->Named('Dashboard');
ok( $system_dashboard && $system_dashboard->Id, 'found the system Dashboard attribute' );
my $system_dashboard_id = $system_dashboard->Id;

my ($system_search) = RT::System->new( RT->SystemUser )->Attributes->Named('Search - My Tickets');
ok( $system_search && $system_search->Id, 'found the built-in "Search - My Tickets" attribute' );
my $system_search_id   = $system_search->Id;
my $system_search_desc = $system_search->Description;

my $attacker_cu = RT::CurrentUser->new($attacker);

sub attribute_intact {
    my ( $id, $name, $description, $object_id, $label ) = @_;
    my $attr = RT::Attribute->new( RT->SystemUser );
    $attr->Load($id);
    is( $attr->Id,          $id,          "$label still exists" );
    is( $attr->Name,        $name,        "$label still named $name" );
    is( $attr->Description, $description, "$label description unchanged" );
    is( $attr->ObjectId,    $object_id,   "$label still owned by #$object_id" );
}

diag 'Built-in "Search - ..." attributes stay readable but not writable';

{
    my $builtin = RT::Attribute->new($attacker_cu);
    $builtin->Load($system_search_id);
    ok( $builtin->CurrentUserHasRight('display'), 'a non-SuperUser may still display the built-in search' );
    is( ref $builtin->Content, 'HASH', 'and read its content, which the default homepage needs' );
    is( $builtin->Description, $system_search_desc, 'and its description, used as the portlet title' );
}

{
    my $search = RT::SavedSearch->new($attacker_cu);
    my ( $ok, $msg ) = $search->LoadById($system_search_id);
    ok( $ok, "built-in search still loads by id: $msg" );

    my ( $del_ok, $del_msg ) = $search->Delete;
    ok( !$del_ok, "built-in search cannot be deleted: $del_msg" );

    my ( $up_ok, $up_msg ) = $search->Update( Name => 'pwned' );
    ok( !$up_ok, "built-in search cannot be renamed: $up_msg" );

    attribute_intact( $system_search_id, 'Search - My Tickets', $system_search_desc, 1, 'built-in search' );
}

$m = RT::Test::Web->new;
ok( $m->login( 'attacker', 'password' ), 'attacker logged in' );

my $forged = sub { $attacker_privacy . '-SavedSearch-' . shift };

# Mason renders an uncaught exception as a 200, so get_ok alone misses it
my $get_ok = sub {
    my ( $path, $label ) = @_;
    $m->get_ok( $url . $path );
    unlike( $m->content, qr/System error|An internal RT error/,
        "$label did not raise an internal error" );
};

diag 'Search/Chart.html must not delete an attribute outside the container';

{
    $get_ok->( '/Search/Chart.html?SavedChartSearchId=' . $forged->($dashboard_id) . '&SavedSearchDelete=1', 'chart delete' );
    attribute_intact( $dashboard_id, 'Dashboard', 'Victim dashboard', $victim->Id, 'victim Dashboard' );

    $get_ok->( '/Search/Chart.html?SavedChartSearchId=' . $forged->($encrypt_id) . '&SavedSearchDelete=1', 'chart delete' );
    attribute_intact( $encrypt_id, 'Encrypt', undef, $queue->Id, 'queue Encrypt' );

    $get_ok->( '/Search/Chart.html?SavedChartSearchId=RT::System-1-SavedSearch-' . $system_search_id . '&SavedSearchDelete=1', 'chart delete of builtin' );
    attribute_intact( $system_search_id, 'Search - My Tickets', $system_search_desc, 1, 'built-in search' );
}

diag 'Search/Build.html must not rewrite or reassign an attribute outside the container';

{
    $m->get_ok( $url . '/Search/Build.html?Query=id>0' );
    $m->submit_form_ok(
        {   form_name => 'BuildQuery',
            fields    => {
                SavedSearchId          => $forged->($dashboard_id),
                SavedSearchDescription => 'pwned',
                SavedSearchOwner       => $attacker_privacy,
            },
            button => 'SavedSearchSave',
        },
        'submitted a forged SavedSearchId'
    );
    attribute_intact( $dashboard_id, 'Dashboard', 'Victim dashboard', $victim->Id, 'victim Dashboard' );
}

diag 'Search/Build.html must not disclose a search outside the container';

{
    $m->get_ok( $url . '/Search/Build.html?SavedSearchLoad=' . $forged->($victim_search_id) );
    $m->content_lacks( 'CONFIDENTIAL-MERGER', "victim's search is not disclosed" );

    $m->get_ok( $url . '/Search/Build.html?SavedSearchLoad=RT::Group-' . $group->Id . '-SavedSearch-' . $group_search_id );
    $m->content_lacks( 'GROUP-ONLY', 'group search is not disclosed to a non-member' );
}

diag 'Articles/Article/Search.html must not delete an attribute outside the container';

{
    $get_ok->( '/Articles/Article/Search.html?CurrentSearch=' . $forged->($dashboard_id) . '&Delete=1', 'articles delete' );
    attribute_intact( $dashboard_id, 'Dashboard', 'Victim dashboard', $victim->Id, 'victim Dashboard' );

    $get_ok->( '/Articles/Article/Search.html?CurrentSearch=RT::System-1-SavedSearch-' . $system_search_id . '&Delete=1', 'articles delete of builtin' );
    attribute_intact( $system_search_id, 'Search - My Tickets', $system_search_desc, 1, 'built-in search' );

    $get_ok->( '/Articles/Article/Search.html?CurrentSearch=RT::System-1-SavedSearch-' . $system_dashboard_id . '&Delete=1', 'articles delete of system dashboard' );
    attribute_intact( $system_dashboard_id, 'Dashboard', $system_dashboard->Description, 1, 'system Dashboard' );

    $get_ok->( '/Articles/Article/Search.html?CurrentSearch=' . $forged->($victim_search_id) . '&Delete=1', 'articles delete' );
    attribute_intact( $victim_search_id, 'SavedSearch', 'Victim search', $victim->Id, "victim's search" );
}

diag 'Search/Build.html must not copy a search outside the container';

{
    my $before = RT::Attributes->new( RT->SystemUser );
    $before->Limit( FIELD => 'Name', VALUE => 'SavedSearch' );
    my $count = $before->Count;

    $get_ok->(
        '/Search/Build.html?Query=id>0&SavedSearchCopy=1&SavedSearchOwner='
            . $attacker_privacy
            . '&SavedSearchId='
            . $forged->($victim_search_id),
        'build copy'
    );
    $m->content_contains( 'Can not load saved search', 'the copy was refused' );

    my $after = RT::Attributes->new( RT->SystemUser );
    $after->Limit( FIELD => 'Name', VALUE => 'SavedSearch' );
    is( $after->Count, $count, 'and nothing was created' );
}

diag 'Search/Build.html still copies a search the user may load';

{
    $m->get_ok( $url . '/Search/Build.html?Query=id>1' );
    $m->submit_form_ok(
        {   form_name => 'BuildQuery',
            fields    => { SavedSearchDescription => 'Copyable' },
            button    => 'SavedSearchSave',
        },
        'saved a search to copy'
    );

    $m->submit_form_ok(
        {   form_name => 'BuildQuery',
            fields    => { SavedSearchDescription => 'Copyable' },
            button    => 'SavedSearchCopy',
        },
        'saved it as new'
    );

    my $copies = RT::Attributes->new( RT->SystemUser );
    $copies->Limit( FIELD => 'Name',        VALUE => 'SavedSearch' );
    $copies->Limit( FIELD => 'Description', VALUE => 'Copyable copy' );
    is( $copies->Count, 1, 'the copy was created' );
}

diag 'The attacker can still use their own saved searches';

{
    $m->get_ok( $url . '/Search/Build.html?Query=id>0' );
    $m->submit_form_ok(
        {   form_name => 'BuildQuery',
            fields    => { SavedSearchDescription => 'Mine' },
            button    => 'SavedSearchSave',
        },
        'saved a search of my own'
    );
    $m->content_contains( q{name="SavedSearchDescription" value="Mine"}, 'search was saved' );

    my ($mine) = $m->content =~ /value="(RT::User-\d+-SavedSearch-\d+)"/;
    ok( $mine, "own search id is $mine" );

    $m->get_ok( $url . "/Search/Build.html?SavedSearchLoad=$mine" );
    $m->content_contains( 'Loaded saved search', 'loaded my own search' );

    $m->get_ok( $url . "/Search/Build.html?SavedSearchDelete=1&SavedSearchId=$mine" );
    $m->content_contains( 'Deleted saved search', 'deleted my own search' );

    my ($mine_id) = $mine =~ /(\d+)$/;
    my $gone = RT::Attribute->new( RT->SystemUser );
    $gone->Load($mine_id);
    is( $gone->Id, undef, 'own search really is gone' );

    my $before = RT::Attributes->new( RT->SystemUser );
    $before->Limit( FIELD => 'Name', VALUE => 'SavedSearch' );
    my $count = $before->Count;

    $m->get_ok( $url . "/Search/Build.html?SavedSearchId=$mine" );

    my $after = RT::Attributes->new( RT->SystemUser );
    $after->Limit( FIELD => 'Name', VALUE => 'SavedSearch' );
    is( $after->Count, $count, 'a stale saved search id creates nothing' );

    $m->get_ok( $url . "/Search/Build.html?SavedSearchDelete=1&SavedSearchId=$mine" );
    $m->content_lacks( 'Deleted saved search', 'deleting a gone search does not claim success' );
}

diag 'A new saved search comes back under the container it went to';

my $sharer = RT::Test->load_or_create_user( Name => 'sharer', Password => 'password' );
ok(
    $sharer->PrincipalObj->GrantRight( Object => RT->System, Right => $_ ),
    "granted sharer $_"
) for qw/ModifySelf CreateSavedSearch LoadSavedSearch ShowSavedSearches EditSavedSearches SuperUser ShowTicket/;

my $sharers = RT::Group->new( RT->SystemUser );
my ( $sharers_id, $sharers_msg ) = $sharers->CreateUserDefinedGroup( Name => 'Sharers' );
ok( $sharers_id, "created group: $sharers_msg" );
ok( $sharers->AddMember( $sharer->PrincipalId ), 'sharer is a member' );

# A chart of nothing dies in RT::Report
my $charted = RT::Test->create_ticket( Queue => 'General', Subject => 'Charted' );
ok( $charted->Id, 'created a ticket for the charts to count' );

my $sharer_m = RT::Test::Web->new;
ok( $sharer_m->login( 'sharer', 'password' ), 'sharer logged in' );

sub searches_on {
    my ( $type, $oid, $search_type ) = @_;
    my $attrs = RT::Attributes->new( RT->SystemUser );
    $attrs->Limit( FIELD => 'Name',       VALUE => 'SavedSearch' );
    $attrs->Limit( FIELD => 'ObjectType', VALUE => $type );
    $attrs->Limit( FIELD => 'ObjectId',   VALUE => $oid );
    return grep { ( $_->SubValue('SearchType') // '' ) eq $search_type } @{ $attrs->ItemsArrayRef };
}

# Each case needs a query of its own, or the chart widget matches one case
# against another case's saved content
my @cases = (
    { label => 'group',  privacy => "RT::Group-$sharers_id", type => 'RT::Group',  oid => $sharers_id, query => 'id>0' },
    { label => 'system', privacy => 'RT::System-1',          type => 'RT::System', oid => 1,           query => 'id>1' },
);

for my $case (@cases) {
    diag "Search/Build.html save then update with $case->{label} privacy";

    $sharer_m->get_ok( $url . '/Search/Build.html?Query=id>0' );
    $sharer_m->submit_form_ok(
        {   form_name => 'BuildQuery',
            fields    => {
                SavedSearchDescription => "Build $case->{label}",
                SavedSearchOwner       => $case->{privacy},
            },
            button => 'SavedSearchSave',
        },
        "saved a $case->{label} search"
    );

    my @searches = searches_on( $case->{type}, $case->{oid}, 'Ticket' );
    is( scalar @searches, 1, "one $case->{label} search exists" );

    my ($form_id) = $sharer_m->content =~ /name="SavedSearchId" value="([^"]*)"/;
    is( $form_id, "$case->{privacy}-SavedSearch-" . $searches[0]->Id,
        'the form carries the id the search was really saved under' );

    $sharer_m->submit_form_ok(
        {   form_name => 'BuildQuery',
            fields    => { SavedSearchDescription => "Build $case->{label} updated" },
            button    => 'SavedSearchSave',
        },
        "updated the $case->{label} search"
    );
    $sharer_m->content_contains( 'Updated saved search', 'the update was reported' );

    @searches = searches_on( $case->{type}, $case->{oid}, 'Ticket' );
    is( scalar @searches, 1, "still one $case->{label} search" );
    is( $searches[0]->Description, "Build $case->{label} updated", 'the description was updated' );
}

for my $case (@cases) {
    diag "Search/Chart.html save then update with $case->{label} privacy";

    $sharer_m->get_ok( $url
            . "/Search/Chart.html?Query=$case->{query}&SavedSearchSave=1&SavedSearchOwner=$case->{privacy}"
            . "&SavedSearchDescription=Chart+$case->{label}" );

    my @searches = searches_on( $case->{type}, $case->{oid}, 'Chart' );
    is( scalar @searches, 1, "one $case->{label} chart exists" );

    my ($form_id) = $sharer_m->content =~ /name="SavedChartSearchId" value="([^"]*)"/;
    is( $form_id, "$case->{privacy}-SavedSearch-" . $searches[0]->Id,
        'the form carries the id the chart was really saved under' );

    $sharer_m->get_ok( $url
            . "/Search/Chart.html?Query=$case->{query}&SavedSearchSave=1&SavedSearchOwner=$case->{privacy}"
            . "&SavedChartSearchId=$form_id&SavedSearchDescription=Chart+$case->{label}+updated" );

    @searches = searches_on( $case->{type}, $case->{oid}, 'Chart' );
    is( scalar @searches, 1, "still one $case->{label} chart" );
    is( $searches[0]->Description, "Chart $case->{label} updated", 'the description was updated' );
}

my @server_warnings = $m->get_warnings;
ok( scalar @server_warnings, 'the server logged its refusals' );

# Articles/Article/Search.html warns when naming a search it could not load
my @unexpected = grep {
           !/is not stored on object|tried to load container user|Could not load object/
        && !/uninitialized value \$_\[1\] in join or string/
} @server_warnings;
is_deeply( \@unexpected, [], 'the server logged nothing except the expected refusals' );

my $mover        = RT::Test->load_or_create_user( Name => 'mover',        Password => 'password' );
my $mover_victim = RT::Test->load_or_create_user( Name => 'mover-victim', Password => 'password' );
my $admin        = RT::Test->load_or_create_user( Name => 'admin',        Password => 'password' );

# Deliberately withheld: EditSavedSearches (searches on anything but oneself).
for my $user ( $mover, $mover_victim ) {
    ok( $user->PrincipalObj->GrantRight( Object => RT->System, Right => $_ ), 'granted ' . $user->Name . " $_" )
        for qw/ModifySelf CreateSavedSearch LoadSavedSearch ShowSavedSearches ShowTicket/;
}

ok( $admin->PrincipalObj->GrantRight( Object => RT->System, Right => $_ ), "granted admin $_" )
    for qw/SuperUser ModifySelf CreateSavedSearch LoadSavedSearch/;

my $outsiders = RT::Group->new( RT->SystemUser );
my ( $outsiders_id, $outsiders_msg ) = $outsiders->CreateUserDefinedGroup( Name => 'Move outsiders' );
ok( $outsiders_id, "created a group the mover does not belong to: $outsiders_msg" );
ok( $outsiders->AddMember( $mover_victim->PrincipalId ), 'victim is a member' );

my $insiders = RT::Group->new( RT->SystemUser );
my ( $insiders_id, $insiders_msg ) = $insiders->CreateUserDefinedGroup( Name => 'Move insiders' );
ok( $insiders_id, "created a group the mover does belong to: $insiders_msg" );
ok( $insiders->AddMember( $mover->PrincipalId ), 'mover is a member' );

# On this group only, so the global containers stay out of reach
ok( $mover->PrincipalObj->GrantRight( Object => $insiders, Right => 'EditSavedSearches' ),
    'granted mover EditSavedSearches on that group' );

my $mover_pri        = 'RT::User-' . $mover->Id;
my $mover_victim_pri = 'RT::User-' . $mover_victim->Id;
my $outsiders_pri    = 'RT::Group-' . $outsiders->Id;
my $insiders_pri     = 'RT::Group-' . $insiders->Id;
my $system_pri       = 'RT::System-1';

sub container_of {
    my $id   = shift;
    my $attr = RT::Attribute->new( RT->SystemUser );
    $attr->Load($id);
    return join '-', $attr->__Value('ObjectType') // '', $attr->__Value('ObjectId') // '';
}

$m = RT::Test::Web->new;
ok( $m->login( 'mover', 'password' ), 'mover logged in' );

# A logged-in user submitting RT's own form sends RT's own Referer, so the CSRF
# heuristics never see these requests
$m->add_header( Referer => $url );

diag 'Search/Build.html must not move a saved search into an unauthorized container';

{
    $m->get_ok( $url . '/Search/Build.html?Query=id>0' );
    $m->submit_form_ok(
        {   form_name => 'BuildQuery',
            fields    => { SavedSearchDescription => 'Web search' },
            button    => 'SavedSearchSave',
        },
        'saved a personal search through the web UI'
    );

    my ($spec) = $m->content =~ /value="(RT::User-\d+-SavedSearch-\d+)"/;
    ok( $spec, "web saved search is $spec" );
    my ($id) = $spec =~ /(\d+)$/;
    is( container_of($id), $mover_pri, "saved search $id starts on $mover_pri" );

    for my $privacy ( $system_pri, $mover_victim_pri, $outsiders_pri ) {
        $m->get_ok( $url
                . '/Search/Build.html?SavedSearchSave=1&SavedSearchDescription=Web+search'
                . "&SavedSearchId=$spec&SavedSearchOwner=$privacy" );
        $m->content_contains( 'Permission Denied', "the move to $privacy was refused" );
        is( container_of($id), $mover_pri, "saved search $id is still on $mover_pri" );
    }

    diag 'A saved search may still be moved where the user could have created it';

    $m->get_ok( $url
            . '/Search/Build.html?SavedSearchSave=1&SavedSearchDescription=Web+search'
            . "&SavedSearchId=$spec&SavedSearchOwner=$insiders_pri" );
    is( container_of($id), $insiders_pri, "saved search $id moved to $insiders_pri" );
}

diag 'A SuperUser may still share a saved search system-wide';

{
    my $super = RT::Test::Web->new;
    ok( $super->login( 'admin', 'password' ), 'admin logged in' );
    $super->add_header( Referer => $url );

    $super->get_ok( $url . '/Search/Build.html?Query=id>0' );
    $super->submit_form_ok(
        {   form_name => 'BuildQuery',
            fields    => { SavedSearchDescription => 'Admin search' },
            button    => 'SavedSearchSave',
        },
        'admin saved a personal search'
    );

    my ($spec) = $super->content =~ /value="(RT::User-\d+-SavedSearch-\d+)"/;
    ok( $spec, "admin saved search is $spec" );
    my ($id) = $spec =~ /(\d+)$/;

    $super->get_ok( $url
            . '/Search/Build.html?SavedSearchSave=1&SavedSearchDescription=Admin+search'
            . "&SavedSearchId=$spec&SavedSearchOwner=$system_pri" );
    is( container_of($id), $system_pri, "admin moved saved search $id to $system_pri" );
}

diag 'Global EditSavedSearches is not SuperUser, so it does not reach RT::System';

my $staff = RT::Test->load_or_create_user( Name => 'staff', Password => 'password' );
ok( $staff->PrincipalObj->GrantRight( Object => RT->System, Right => $_ ), "granted staff $_" )
    for qw/ModifySelf CreateSavedSearch LoadSavedSearch ShowSavedSearches EditSavedSearches ShowTicket/;

my $staff_pri = 'RT::User-' . $staff->Id;

{
    my $staff_m = RT::Test::Web->new;
    ok( $staff_m->login( 'staff', 'password' ), 'staff logged in' );
    $staff_m->add_header( Referer => $url );

    $staff_m->get_ok( $url . '/Search/Build.html?Query=id>2' );
    $staff_m->submit_form_ok(
        {   form_name => 'BuildQuery',
            fields    => { SavedSearchDescription => 'Staff search' },
            button    => 'SavedSearchSave',
        },
        'staff saved a personal search'
    );

    my ($spec) = $staff_m->content =~ /value="(RT::User-\d+-SavedSearch-\d+)"/;
    ok( $spec, "staff saved search is $spec" );
    my ($id) = $spec =~ /(\d+)$/;

    $staff_m->get_ok( $url
            . '/Search/Build.html?SavedSearchSave=1&SavedSearchDescription=Staff+search'
            . "&SavedSearchId=$spec&SavedSearchOwner=$system_pri" );
    $staff_m->content_contains( 'Permission Denied', "the move to $system_pri was refused" );
    is( container_of($id), $staff_pri, "saved search $id is still on $staff_pri" );
}

my @move_server_warnings = $m->get_warnings;
is( scalar( grep { !m{tried to load container user|Could not load object of type} } @move_server_warnings ),
    0, 'the server logged nothing except the expected refusals' );

done_testing;
