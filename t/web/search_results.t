use strict;
use warnings;

use URI;
use RT::Test tests => undef;

my ( $baseurl, $m ) = RT::Test->started_ok;

RT::Test->create_tickets(
    {   Queue   => 'General',
        Subject => 'Requestor order test',
        Content => 'test',
    },
    { Requestor => 'alice@localhost', },
    { Requestor => 'richard@localhost', },
    { Requestor => 'bob@localhost', },
);

for my $cf_type (qw/Freeform Date DateTime/) {
    my $cf = RT::Test->load_or_create_custom_field(
        Name       => "${cf_type}Example",
        Type       => $cf_type,
        Queue      => 0,
        LookupType => 'RT::Queue-RT::Ticket',
    );
    ok $cf && $cf->id, "Created $cf_type custom field";
}

ok $m->login, 'logged in';

$m->get_ok('/Search/Results.html?Query=id>0');
$m->follow_link_ok( { text => 'Requestor' } );
$m->text_like( qr/alice.*bob.*richard/i, 'Order by Requestors ASC' );
$m->follow_link_ok( { text_regex => qr/Requestor/ } );
$m->text_like( qr/richard.*bob.*alice/i, , 'Order by Requestors DESC' );

diag "Column alignment from the Format only maps to known classes";
{
    my $uri = URI->new("$baseurl/Search/Results.html");
    $uri->query_form( Query => 'id > 0', Format => "'__id__/ALIGN:center'" );
    $m->get_ok($uri);

    my $header = $m->dom->at('table.ticket-list th.collection-as-table');
    like( $header->attr('class'), qr{\btext-center\b}, 'a known alignment is rendered as its class' );

    my $align = q{left" title="injected};
    $uri->query_form( Query => 'id > 0', Format => "'__id__/ALIGN:$align'" );
    $m->get_ok($uri);

    $header = $m->dom->at('table.ticket-list th.collection-as-table');
    is_deeply( [ keys %{ $header->attr } ], ['class'], 'alignment adds no attribute of its own' );
    unlike( $header->attr('class'), qr{injected|\btext-(?:start|center|end)\b},
        'an unknown alignment is not rendered' );
}

diag "Test extended status column map when 'UseSQLForACLChecks' is false";
{
    RT::Test->stop_server;
    RT->Config->Set( '$UseSQLForACLChecks' => 0 );
    ( $baseurl, $m ) = RT::Test->started_ok;

    my $queue_a = RT::Test->load_or_create_queue( Name => 'A' );
    ok $queue_a && $queue_a->id, 'loaded or created queue_a';
    my $qa_id = $queue_a->id;

    my $user_a = RT::Test->load_or_create_user(
        Name => 'user_a', Password => 'password', Privileged => 1
    );
    ok $user_a && $user_a->id, 'loaded or created user';
    my $m_user_a = RT::Test::Web->new;
    ok( $m_user_a->login( 'user_a', 'password' ), 'logged in as user_a' );

    RT::Test->set_rights(
        { Principal => 'Everyone', Right => [qw(SeeQueue)] },
        { Principal => 'Requestor', Right => [qw(ShowTicket)] },
    );

    my $ticket = RT::Ticket->new( RT->SystemUser );
    my ($id, $txn, $msg) = $ticket->Create(
        Queue     => 'A',
        Subject   => 'Parent Ticket',
        Requestor => 'dave@localost',
    );
    ok $id;

    # Create ticket with DependsOn relationship
    (my $new_id, $txn, $msg) = $ticket->Create(
        Queue     => 'A',
        Subject   => 'Child Ticket',
        Requestor => 'user_a',
        DependsOn => $id
    );

    # Do a search with extended status column but the logged in user can only see
    # the DependedOn ticket.
    $m_user_a->get_ok( "/Search/Results.html?Query=id>0&Format='__id__','__ExtendedStatus__'" );
    $m_user_a->content_lacks('Invalid column', 'No invalid column map results from extended status');
}

diag 'Test date columns for calendar display mode';
{
    ok $m->login, 'logged in';
    $m->get_ok("/Search/Calendar.html?Query=id>0&Format='__id__', CF.FreeformExample");
    $m->content_contains( 'No date columns were found' );

    for my $field (qw/Created Starts Started Due LastUpdated Resolved/) {
        for my $column ( $field, "${field}Relative", "__${field}__", "__${field}Relative__" ) {
            $m->get_ok("/Search/Calendar.html?Query=id>0&Format='__id__', $column");
            $m->content_lacks( 'No date columns were found', "Date column $column works" );
        }
    }

    for my $field (qw/DateExample DateTimeExample/) {
        for my $column (
            "CF.$field",                    "CF.{$field}",
            "CustomField.$field",           "CustomField.{$field}",
            "__CF.${field}__",              "__CF.{$field}__",
            "__CustomField.${field}__",     "__CustomField.{$field}__",
            "CustomFieldView.$field",       "CustomFieldView.{$field}",
            "__CustomFieldView.${field}__", "__CustomFieldView.{$field}__",
            )
        {
            $m->get_ok("/Search/Calendar.html?Query=id>0&Format='__id__', $column");
            $m->content_lacks( 'No date columns were found', "Date column $column works" );
        }
    }
}

diag "Active/Inactive options in the Status column filter (tickets)";
{
    my $uri = URI->new( $baseurl . '/Views/Component/FilterTickets' );
    $uri->query_form( Attribute => 'Status', Query => 'id > 0' );
    $m->get_ok( $uri, 'Fetched FilterTickets Status panel' );
    $m->content_contains( 'value="__Active__"',   'Active option rendered' );
    $m->content_contains( 'value="__Inactive__"', 'Inactive option rendered' );
    $m->content_contains( '>Active<',   'Active label rendered' );
    $m->content_contains( '>Inactive<', 'Inactive label rendered' );

    my $applied = URI->new( $baseurl . '/Views/Component/FilterTickets' );
    $applied->query_form(
        Attribute => 'Status',
        Query     => '( id > 0 ) AND ( Status = "__Active__" )',
        BaseQuery => 'id > 0',
    );
    $m->get_ok( $applied, 'Fetched FilterTickets Status panel with __Active__ applied' );
    $m->content_like(
        qr/id="Status-__Active__"[^>]*checked/,
        'Active checkbox is checked when Status = "__Active__" is applied'
    );
    $m->content_unlike(
        qr/id="Status-__Inactive__"[^>]*checked/,
        'Inactive checkbox is not checked'
    );

    my $inactive = URI->new( $baseurl . '/Views/Component/FilterTickets' );
    $inactive->query_form(
        Attribute => 'Status',
        Query     => '( id > 0 ) AND ( Status = "__Inactive__" )',
        BaseQuery => 'id > 0',
    );
    $m->get_ok( $inactive, 'Fetched FilterTickets Status panel with __Inactive__ applied' );
    $m->content_like(
        qr/id="Status-__Inactive__"[^>]*checked/,
        'Inactive checkbox is checked when Status = "__Inactive__" is applied'
    );
}

done_testing;
