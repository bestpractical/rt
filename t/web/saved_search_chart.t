use strict;
use warnings;

use RT::Test tests => undef;
my ( $url, $m ) = RT::Test->started_ok;
use RT::Attribute;
use URI::Escape 'uri_escape_utf8';

my $search = RT::Attribute->new(RT->SystemUser);
my $ticket = RT::Ticket->new(RT->SystemUser);
my ( $ret, $msg ) = $ticket->Create(
    Subject   => 'base ticket' . $$,
    Queue     => 'general',
    Owner     => 'root',
    Requestor => 'root@localhost',
    MIMEObj   => MIME::Entity->build(
        From    => 'root@localhost',
        To      => 'rt@localhost',
        Subject => 'base ticket' . $$,
        Data    => "",
    ),
);
ok( $ret, "ticket created: $msg" );

ok( $m->login, 'logged in' );

$m->get_ok( $url . "/Search/Chart.html?Query=" . 'id=1' );
my ($owner) = $m->content =~ /value="(RT::User-\d+)"/;

$m->submit_form(
    form_name => 'SaveSearch',
    fields    => {
        SavedSearchDescription => 'first chart',
        SavedSearchOwner       => $owner,
    },
    button => 'SavedSearchSave',
);

$m->content_contains("Chart first chart saved", 'saved first chart' );

my ( $search_uri, $id ) = $m->content =~ /value="(RT::User-\d+-SavedSearch-(\d+))"/;
$m->submit_form(
    form_name => 'SaveSearch',
    fields    => { SavedSearchLoad => $search_uri },
);

$m->content_like( qr/name="SavedSearchDelete"\s+value="Delete"/,
    'found Delete button' );
$m->content_like(
    qr/name="SavedSearchDescription"\s+value="first chart"/,
    'found Description input with the value filled'
);
$m->content_like( qr/name="SavedSearchSave"\s+value="Update"/,
    'found Update button' );
$m->content_unlike( qr/name="SavedSearchSave"\s+value="Save"/,
    'no Save button' );

$m->submit_form(
    form_name => 'SaveSearch',
    fields    => {
        Query          => 'id=2',
        GroupBy        => 'Status',
        ChartStyle     => 'pie',
    },
    button => 'SavedSearchSave',
);

$m->content_contains("Chart first chart updated", 'found updated message' );
$m->content_contains("id=2",                      'Query is updated' );
$m->content_like( qr/value="Status"\s+selected="selected"/,
    'GroupBy is updated' );
$m->content_like( qr/value="pie"\s+selected="selected"/,
    'ChartType is updated' );
ok( $search->Load($id) );
is( $search->SubValue('Query'), 'id=2', 'Query is indeed updated' );
is( $search->SubValue('GroupBy'),
    'Status', 'GroupBy is indeed updated' );
is( $search->SubValue('ChartStyle'), 'pie', 'ChartStyle is indeed updated' );

# finally, let's test delete
$m->submit_form(
    form_name => 'SaveSearch',
    button    => 'SavedSearchDelete',
);
$m->content_contains("Chart first chart deleted", 'found deleted message' );
$m->content_unlike( qr/value="RT::User-\d+-SavedSearch-\d+"/,
    'no saved search' );

for ('A' .. 'F') {
    $ticket->Create(
        Subject   => $$ . $_,
    );
}

for ([A => 'subject="'.$$.'A"'], [BorC => 'subject="'.$$.'B" OR subject="'.$$.'C"']) {
    $m->get_ok('/Search/Edit.html');
    $m->form_name('BuildQueryAdvanced');
    $m->field('Query', $_->[1]);
    $m->submit;

    # Save the search
    $m->follow_link_ok({id => 'page-chart'});
    $m->form_name('SaveSearch');
    $m->field(SavedSearchDescription => $_->[0]);
    $m->click_ok('SavedSearchSave');
    $m->text_contains('Chart ' . $_->[0] . ' saved.');

}

$m->submit_form(
    form_name => 'SaveSearch',
    fields    => {
        SavedSearchDescription => 'a copy',
        SavedSearchOwner       => $owner,
    },
    button => 'SavedSearchCopy',
);
$m->text_contains('Chart a copy saved.');

$m->form_name('SaveSearch');
my @saved_search_ids =
    $m->current_form->find_input('SavedSearchLoad')->possible_values;
shift @saved_search_ids; # first value is blank

cmp_ok(@saved_search_ids, '==', 3, '3 saved charts were made');

# TODO get find_link('page-chart')->URI->params to work...
sub page_chart_link_has {
    my ($m, $id, $msg) = @_;

    $Test::Builder::Level = $Test::Builder::Level + 1;

    (my $dec_id = $id) =~ s/:/%3A/g;

    my $chart_url = $m->find_link(id => 'page-chart')->url;
    like(
        $chart_url, qr{SavedChartSearchId=\Q$dec_id\E},
        $msg || 'Page chart link matches the pattern we expected'
    );
}

for my $i ( 0 .. 2 ) {
    $m->form_name('SaveSearch');

    # load chart $saved_search_ids[$i]
    $m->field( 'SavedSearchLoad' => $saved_search_ids[$i] );
    $m->click('SavedSearchLoadSubmit');
    page_chart_link_has( $m, $saved_search_ids[$i] );
    is( $m->form_number(3)->value('SavedChartSearchId'), $saved_search_ids[$i] );
}

diag "testing the content of chart copy content";
{
    my ($from) = $saved_search_ids[1] =~ /SavedSearch-(\d+)$/;
    my ($to)   = $saved_search_ids[2] =~ /SavedSearch-(\d+)$/;
    my $from_attr = RT::Attribute->new( RT->SystemUser );
    $from_attr->Load($from);
    ok( $from_attr->Id, "Found attribute #$from" );
    my $to_attr = RT::Attribute->new( RT->SystemUser );
    $to_attr->Load($to);
    ok( $to_attr->Id, "Found attribute #$to" );
    is_deeply( $from_attr->Content, $to_attr->Content, 'Chart copy content is correct' );
}

diag "saving a chart without changing its config shows up on dashboards (I#31557)";
{
    $m->get_ok( $url . "/Search/Chart.html?Query=" . 'id!=-1' );
    $m->submit_form(
        form_name => 'SaveSearch',
        fields    => {
            SavedSearchDescription => 'chart without updates',
            SavedSearchOwner       => $owner,
        },
        button => 'SavedSearchSave',
    );

    $m->form_name('SaveSearch');
    @saved_search_ids =
        $m->current_form->find_input('SavedSearchLoad')->possible_values;
    shift @saved_search_ids; # first value is blank
    my $chart_without_updates_id = $saved_search_ids[3];
    ok($chart_without_updates_id, 'got a saved chart id');

    my ($privacy, $user_id, $search_id) = $chart_without_updates_id =~ /^(RT::User-(\d+))-SavedSearch-(\d+)$/;
    my $user = RT::User->new(RT->SystemUser);
    $user->Load($user_id);
    is($user->Name, 'root', 'loaded user');
    my $currentuser = RT::CurrentUser->new($user);

    my $search = RT::SavedSearch->new($currentuser);
    $search->Load($privacy, $search_id);
    is($search->Name, 'chart without updates', 'loaded search');
    is($search->GetParameter('ChartStyle'), 'bar+table+sql', 'chart correctly initialized with default ChartStyle');
    is($search->GetParameter('Height'), undef, 'no height by default');
    is($search->GetParameter('Width'), undef, 'no width by default');
    is($search->GetParameter('Query'), 'id!=-1', 'chart correctly initialized with Query');
    is($search->GetParameter('SearchType'), 'Chart', 'chart correctly initialized with SearchType');
    is_deeply($search->GetParameter('GroupBy'), ['Status'], 'chart correctly initialized with default GroupBy');
    is_deeply($search->GetParameter('ChartFunction'), ['COUNT'], 'chart correctly initialized with default ChartFunction');
}

diag "test chart content with default parameters";
{
    $m->get_ok( $url . "/Search/Chart.html?Query=" . 'id!=-1' );
    $m->follow_link_ok( { text => 'Chart' } );    # Get all the default parameters
    $m->submit_form(
        form_name => 'SaveSearch',
        fields    => {
            SavedSearchDescription => 'chart with default parameters',
            SavedSearchOwner       => $owner,
        },
        button => 'SavedSearchSave',
    );

    $m->form_name('SaveSearch');
    my $load_select = $m->current_form->find_input('SavedSearchLoad');
    my @labels      = $load_select->value_names;
    my @values      = $load_select->possible_values;
    require List::MoreUtils;
    my %label_value = List::MoreUtils::mesh( @labels, @values );

    my $chart_id = $label_value{'chart with default parameters'};
    ok( $chart_id, 'got a saved chart id' );

    my ( $privacy, $user_id, $search_id ) = $chart_id =~ /^(RT::User-(\d+))-SavedSearch-(\d+)$/;
    my $user = RT::User->new( RT->SystemUser );
    $user->Load($user_id);
    is( $user->Name, 'root', 'loaded user' );
    my $currentuser = RT::CurrentUser->new($user);

    my $search = RT::SavedSearch->new($currentuser);
    $search->Load( $privacy, $search_id );
    ok( !exists $search->{Attribute}->Content->{''}, 'No empty key' );
}

diag 'testing transaction saved searches';
{
    $m->get_ok("/Search/Chart.html?Class=RT::Transactions&Query=Type=Create");
    $m->submit_form(
        form_name => 'SaveSearch',
        fields    => {
            SavedSearchDescription => 'txn chart 1',
            SavedSearchOwner       => $owner,
        },
        button => 'SavedSearchSave',
    );
    $m->form_name('SaveSearch');
    @saved_search_ids = $m->current_form->find_input('SavedSearchLoad')->possible_values;
    shift @saved_search_ids;    # first value is blank
    my $chart_without_updates_id = $saved_search_ids[0];
    ok( $chart_without_updates_id, 'got a saved chart id' );
    is( scalar @saved_search_ids, 1, 'got only one saved chart id' );

    my ( $privacy, $user_id, $search_id ) = $chart_without_updates_id =~ /^(RT::User-(\d+))-SavedSearch-(\d+)$/;
    my $user = RT::User->new( RT->SystemUser );
    $user->Load($user_id);
    is( $user->Name, 'root', 'loaded user' );
    my $currentuser = RT::CurrentUser->new($user);

    my $search = RT::SavedSearch->new($currentuser);
    $search->Load( $privacy, $search_id );
    is( $search->Name, 'txn chart 1', 'loaded search' );
}


diag 'testing asset saved searches';
{
    $m->get_ok("/Search/Chart.html?Class=RT::Assets&Query=id>0");
    $m->submit_form(
        form_name => 'SaveSearch',
        fields    => {
            SavedSearchDescription => 'asset chart 1',
            SavedSearchOwner       => $owner,
        },
        button => 'SavedSearchSave',
    );
    $m->form_name('SaveSearch');
    @saved_search_ids = $m->current_form->find_input('SavedSearchLoad')->possible_values;
    shift @saved_search_ids;    # first value is blank
    my $chart_without_updates_id = $saved_search_ids[0];
    ok( $chart_without_updates_id, 'got a saved chart id' );
    is( scalar @saved_search_ids, 1, 'got only one saved chart id' );

    my ( $privacy, $user_id, $search_id ) = $chart_without_updates_id =~ /^(RT::User-(\d+))-SavedSearch-(\d+)$/;
    my $user = RT::User->new( RT->SystemUser );
    $user->Load($user_id);
    is( $user->Name, 'root', 'loaded user' );
    my $currentuser = RT::CurrentUser->new($user);

    my $search = RT::SavedSearch->new($currentuser);
    $search->Load( $privacy, $search_id );
    is( $search->Name, 'asset chart 1', 'loaded search' );
}

diag 'Names and values in chart tables are escaped';
{
    my $xss = RT::Test->xss_payload;

    my $chart_queue = RT::Test->load_or_create_queue( Name => 'Chart escaping' );
    ok( $chart_queue->id, 'created a queue' );

    my $cf = RT::CustomField->new( RT->SystemUser );
    my ( $ok, $msg ) = $cf->Create(
        Name       => "Ticket CF $xss",
        Type       => 'Freeform',
        MaxValues  => 1,
        LookupType => RT::Ticket->CustomFieldLookupType,
    );
    ok( $ok, "created a ticket custom field with markup in its name: $msg" );
    ( $ok, $msg ) = $cf->AddToObject($chart_queue);
    ok( $ok, "applied the custom field to the queue: $msg" );

    my $role = RT::CustomRole->new( RT->SystemUser );
    ( $ok, $msg ) = $role->Create( Name => "Role $xss", MaxValues => 1 );
    ok( $ok, "created a custom role with markup in its name: $msg" );
    ( $ok, $msg ) = $role->AddToObject( $chart_queue->id );
    ok( $ok, "applied the custom role to the queue: $msg" );

    my $chart_ticket = RT::Test->create_ticket(
        Queue                    => $chart_queue->id,
        Subject                  => 'Escaping of generated labels',
        'CustomField-' . $cf->id => "Value $xss",
    );
    ok( $chart_ticket->id, 'created a ticket' );

    my $chart_url = sub {
        my $group_by = shift;
        my $query    = shift || 'Queue = "Chart escaping"';
        return
              $url
            . '/Search/Chart.html?ChartStyle=table&Query='
            . uri_escape_utf8($query)
            . '&GroupBy='
            . uri_escape_utf8($group_by);
    };
    my $chart_text = sub {
        my $chart = $m->dom->at('table.chart');
        return $chart ? $chart->all_text : '';
    };

    $m->get_ok( $chart_url->( 'CF.{' . $cf->id . '}' ) );
    $m->no_injected_markup_ok('chart grouped by a custom field');
    ok( $m->dom->at('table.chart'), 'chart table is rendered' );
    like( $chart_text->(), qr/\Q@{[ $cf->Name ]}\E/, 'custom field name is rendered as text in the chart header' );
    like( $chart_text->(), qr/\QValue $xss\E/,     'custom field value is rendered as text in the chart body' );
    ok( $m->dom->at('table.chart a[href*="Search/Results.html"]'), 'chart table still links to search results' );

    # Without ChartStyle the JS chart carries the raw values as JavaScript strings, so the payload
    # may appear as written but must not close the script element.
    $m->get_ok( $url
            . '/Search/Chart.html?Query='
            . uri_escape_utf8('Queue = "Chart escaping"')
            . '&GroupBy='
            . uri_escape_utf8( 'CF.{' . $cf->id . '}' ) );
    $m->no_injected_markup_ok( 'default chart style', CheckContent => 0 );
    ok( $m->content !~ m{</script><img}, 'the value does not close the script element of the JS chart' );
    like( $chart_text->(), qr/\QValue $xss\E/, 'chart table still renders the value as text' );

    $m->get_ok( $chart_url->( 'CustomRole.{' . $role->id . '}.Name' ) );
    $m->no_injected_markup_ok('chart grouped by a custom role');
    ok( $m->dom->at('table.chart'), 'chart table is rendered' );
    like( $chart_text->(), qr/\Q@{[ $role->Name ]}\E/, 'custom role name is rendered as text in the chart header' );

    my $user = RT::User->new( RT->SystemUser );
    ( $ok, $msg ) = $user->Create(
        Name         => "User $xss",
        EmailAddress => 'escaping@example.com',
        Privileged   => 1,
    );
    ok( $ok, "created a user with markup in the name: $msg" );
    ( $ok, $msg ) = $chart_ticket->AddWatcher( Type => $role->GroupType, PrincipalId => $user->PrincipalId );
    ok( $ok, "added the user to the custom role: $msg" );

    $m->get_ok( $chart_url->( 'CustomRole.{' . $role->id . '}.Name' ) );
    $m->no_injected_markup_ok('chart grouped by a custom role holder');
    like( $chart_text->(), qr/\Q@{[ $user->Name ]}\E/, 'user name is rendered as text in the chart body' );

    my $queue_payload = RT::Test->load_or_create_queue( Name => "Queue $xss" );
    ok( $queue_payload->id, 'created a queue with markup in its name' );
    my $other_ticket = RT::Test->create_ticket(
        Queue   => $queue_payload->id,
        Subject => 'Escaping of generated labels',
    );
    ok( $other_ticket->id, 'created a ticket in it' );

    $m->get_ok( $chart_url->( 'Queue', 'id > 0' ) );
    $m->no_injected_markup_ok('chart grouped by queue');
    ok( $m->dom->at('table.chart'), 'chart table is rendered' );
    like( $chart_text->(), qr/\Q@{[ $queue_payload->Name ]}\E/, 'queue name is rendered as text in the chart body' );

    my $catalog = RT::Catalog->new( RT->SystemUser );
    ( $ok, $msg ) = $catalog->Create( Name => "Catalog $xss" );
    ok( $ok, "created a catalog with markup in its name: $msg" );

    my $asset = RT::Asset->new( RT->SystemUser );
    ( $ok, $msg ) = $asset->Create( Catalog => $catalog->id, Name => 'Escaping of generated labels' );
    ok( $ok, "created an asset in it: $msg" );

    $m->get_ok( $url
            . '/Search/Chart.html?ChartStyle=table&Class=RT::Assets&Query='
            . uri_escape_utf8('id > 0')
            . '&GroupBy=Catalog' );
    $m->no_injected_markup_ok('asset chart grouped by catalog');
    ok( $m->dom->at('table.chart'), 'chart table is rendered' );
    like( $chart_text->(), qr/\Q@{[ $catalog->Name ]}\E/, 'catalog name is rendered as text in the chart body' );
}

done_testing;
