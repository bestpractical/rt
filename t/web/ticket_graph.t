use strict;
use warnings;

use RT::Test tests => undef;
use URI::Escape qw(uri_escape uri_escape_utf8);

plan skip_all => 'GraphViz required.'
    unless RT::StaticUtil::RequireModule("GraphViz2");

my ($base, $m) = RT::Test->started_ok;
$m->login;

diag 'CVE-2011-5092: LeadingLink and ShowLinks cannot call ticket methods';

for my $arg (qw(LeadingLink ShowLinks)) {
    my $ticket = RT::Test->create_ticket(
        Queue   => 'General',
        Subject => 'testing',
    );
    ok $ticket->id, 'created ticket';

    ok !$ticket->ToldObj->IsSet, 'no Told';
    $m->get_ok("$base/Ticket/Graphs/index.html?$arg=SetTold;id=" . $ticket->id);

    $ticket->Load($ticket->id); # cache busting

    ok !$ticket->ToldObj->IsSet, 'still no Told';
    $m->content_lacks('GotoFirstItem', 'no GotoFirstItem error');
    $m->content_like(qr|<svg.+?<a xlink:href=['"]/Ticket/Display\.html\?id=@{[$ticket->id]}|s, 'found image element');
}

my $ticket = RT::Test->create_ticket(
    Queue   => 'General',
    Subject => 'graph direction',
);
ok( $ticket->id, 'created ticket' );

my $payload = 'TB" ]; graph [ URL="javascript:alert(1)" rankdir="TB';

diag 'Direction is constrained in the generated DOT source';

require RT::Graph::Tickets;
my $graph = RT::Graph::Tickets->TicketLinks(
    Ticket    => $ticket,
    Graph     => undef,
    Direction => $payload,
);
$graph->run( im_format => 'cmapx' );

my $dot = $graph->dot_input;
is( scalar( () = $dot =~ /graph \[/g ), 1,
    'DOT source has exactly one graph attribute statement' );
like( $dot, qr/^\s*graph \[ rankdir="TB" \]\s*$/m,
    'rankdir falls back to TB for a Direction outside the allowed list' );
unlike( $dot, qr/javascript:/,
    'no injected javascript: URL in the DOT source' );

diag 'Allowed directions are still honored';

for my $direction ( qw(TB LR BT RL) ) {
    my $ok_graph = RT::Graph::Tickets->TicketLinks(
        Ticket    => $ticket,
        Graph     => undef,
        Direction => $direction,
    );
    $ok_graph->run( im_format => 'cmapx' );
    like( $ok_graph->dot_input, qr/^\s*graph \[ rankdir="\Q$direction\E" \]\s*$/m,
        "rankdir=$direction passed through" );
}

diag 'The rendered graph never carries a script-capable SVG link';

$m->get_ok( "$base/Ticket/Graphs/index.html?id=" . $ticket->id
        . "&Direction=" . uri_escape_utf8($payload) );
$m->content_lacks( 'xlink:href="javascript:',
    'no script-capable link in the inline SVG' );

my $svg = $m->dom->at('svg:has(g.graph)');
ok( $svg, 'response contains an inline SVG graph' );
my @hrefs = map { $_->attr('xlink:href') } $svg->find('a')->each;
is( scalar(@hrefs), 1, 'SVG has exactly one link, for the single ticket node' );
is( $hrefs[0], RT->Config->Get('WebPath') . '/Ticket/Display.html?id=' . $ticket->id,
    'the only SVG link points at the ticket' );

my @selected = $m->dom->find('select[name=Direction] option[selected]')->each;
is( scalar(@selected), 1, 'the Direction select has exactly one option selected' );
is( $selected[0]->attr('value'), 'TB',
    'the Direction select agrees with the direction the graph was drawn in' );

# RT draws a node for a linked ticket the reader cannot see, labeled with nothing but its id.

my $general = RT::Test->load_or_create_queue( Name => 'General' );
ok( $general->id, 'loaded the General queue' );

my $hidden_queue = RT::Test->load_or_create_queue( Name => 'SECRETQUEUE' );
ok( $hidden_queue->id, 'created a queue for the tickets under test' );

my $cf = RT::CustomField->new( RT->SystemUser );
my ( $ok, $msg ) = $cf->Create(
    Name       => 'GraphSecret',
    Type       => 'FreeformSingle',
    LookupType => 'RT::Queue-RT::Ticket',
);
ok( $ok, "created a global ticket custom field: $msg" );
( $ok, $msg ) = $cf->AddToObject( RT::Queue->new( RT->SystemUser ) );
ok( $ok, "applied it globally: $msg" );

my $owner = RT::Test->load_or_create_user( Name => 'hidden_owner' );
ok( $owner->id, 'created the user who owns the ticket under test' );

my $spy = RT::Test->load_or_create_user( Name => 'spy', Password => 'password' );
ok( $spy->id, 'created the user who reads the graph' );

ok( RT::Test->set_rights(
        { Principal => $owner, Object => $hidden_queue, Right => [qw(SeeQueue ShowTicket OwnTicket)] },
        { Principal => $spy,   Object => $general,      Right => [qw(SeeQueue ShowTicket)] },
        { Principal => $spy,   Object => RT->System,    Right => ['SeeCustomField'] },
    ),
    'granted the reader rights in General only, and SeeCustomField globally'
);

my $root = RT::User->new( RT->SystemUser );
$root->Load('root');
ok( $root->id, 'loaded the root user' );

my ( $visible_id, $hidden_id ) = do {
    my $visible = RT::Test->create_ticket(
        Queue                    => $general->id,
        Subject                  => 'visible ticket',
        Owner                    => $root->id,
        'CustomField-' . $cf->id => 'VISIBLECFVALUE',
    );

    my $hidden = RT::Test->create_ticket(
        Queue                    => $hidden_queue->id,
        Subject                  => 'SECRETSUBJECT',
        Owner                    => $owner->id,
        Requestor                => 'secret-requestor@example.com',
        'CustomField-' . $cf->id => 'SECRETCFVALUE',
    );

    ( $ok, $msg ) = $visible->AddLink( Type => 'RefersTo', Target => $hidden->id );
    ok( $ok, "the visible ticket refers to the one under test: $msg" );

    ( $visible->id, $hidden->id );
};

{
    my $as_spy = RT::Ticket->new( RT::CurrentUser->new($spy) );
    $as_spy->Load($hidden_id);
    ok( !$as_spy->CurrentUserCanSee, 'the reader has no ShowTicket on the ticket under test' );
}

my $properties = join '&', ( map { "Level-2-Properties=$_" } qw(Subject Status Queue Owner Requestors) ),
    'Level-2-Properties=' . uri_escape('CF.{GraphSecret}');
my $graph_url = '/Ticket/Graphs/index.html?MaxDepth=0&LeadingLink=RefersTo&id=';

$m = RT::Test::Web->new;
ok( $m->login( 'spy', 'password' ), 'logged in as the reader' );

diag 'properties of a linked ticket the reader cannot see';
{
    $m->get_ok( $graph_url . $visible_id . '&Level-1-Properties=Subject&Level-1-Properties=Owner&' . $properties );

    my $node = hidden_node($m);
    is( node_text($node), $hidden_id, 'its label is its id and nothing else' );
    ok( !$node->at('a'), 'it has no link and no tooltip' );
    unlike( $m->content, qr/Display\.html\?id=$hidden_id\b/, 'nothing in the page links to it' );

    unlike( $m->content, qr/SECRETSUBJECT/,    'its subject is not in the page' );
    unlike( $m->content, qr/SECRETCFVALUE/,    'its custom field value is not in the page' );
    unlike( $m->content, qr/hidden_owner/,     'its owner is not in the page' );
    unlike( $m->content, qr/secret-requestor/, 'its requestor is not in the page' );
    unlike( $m->content, qr/SECRETQUEUE/,      'its queue is not in the page' );
}

diag 'the same properties for the ticket the reader can see';
{
    my $node = visible_node($m);
    is( node_text($node), $visible_id . '|Subject: visible ticket|Owner: root',
        'its label carries the properties that were asked for' );
    is( node_link($node)->attr('xlink:href'), "/Ticket/Display.html?id=$visible_id",
        'it links to the ticket display page' );
    is( node_link($node)->attr('xlink:title'), 'visible ticket', 'its tooltip is its subject' );
}

diag 'the fill legend of a linked ticket the reader cannot see';
{
    $m->get_ok( $graph_url . $visible_id . '&FillUsing=Owner' );
    is_deeply( [ fill_legend($m) ], ['root'], 'the legend lists the owner of the visible ticket only' );
    unlike( $m->content, qr/hidden_owner/, 'the owner of the ticket under test is not in the page' );

    $m->get_ok( $graph_url . $visible_id . '&FillUsing=' . uri_escape('CF.{GraphSecret}') );
    is_deeply( [ fill_legend($m) ], ['VISIBLECFVALUE'],
        'the legend lists the custom field value of the visible ticket only' );
    unlike( $m->content, qr/SECRETCFVALUE/, 'the custom field value of the ticket under test is not in the page' );
}

diag 'the graph a reader with rights on both queues gets';
{
    ok( RT::Test->add_rights( { Principal => $spy, Object => $hidden_queue, Right => [qw(SeeQueue ShowTicket)] } ),
        'granted the reader rights in the other queue too'
    );

    $m->get_ok( $graph_url . $visible_id . '&' . $properties );

    my $node = hidden_node($m);
    is( node_link($node)->attr('xlink:href'), "/Ticket/Display.html?id=$hidden_id",
        'it links to the ticket display page once the reader may see it' );
    is( node_link($node)->attr('xlink:title'), 'SECRETSUBJECT', 'its tooltip is its subject' );
    is( node_text($node),
        join( '|',
            $hidden_id,
            'Subject: SECRETSUBJECT',
            'Status: new',
            'Queue: SECRETQUEUE',
            'Owner: hidden_owner',
            'Requestors: secret-requestor@example.com',
            'GraphSecret: SECRETCFVALUE',
        ),
        'the properties render once the reader may see them'
    );
}

sub graph_node {
    my $m  = shift;
    my $id = shift;

    my $svg = $m->dom->at('svg:has(g.graph)');
    ok( $svg, 'the graph is rendered inline' );

    my @nodes = grep { $_->at('title')->text eq $id } $svg->find('g.node')->each;
    is( scalar @nodes, 1, "the graph has one node for ticket #$id" );
    return $nodes[0];
}

sub node_link {
    my $node = shift;
    my $link = $node->at('a');
    ok( $link, 'the node has a link' );
    return $link;
}

sub hidden_node  { return graph_node( shift, $hidden_id ) }
sub visible_node { return graph_node( shift, $visible_id ) }

sub node_text {
    my $node = shift;
    return $node->find('text')->map('text')->join('|');
}

sub fill_legend {
    my $m = shift;
    return sort $m->dom->find('span.value[style*="background-color"]')->map('text')->each;
}

done_testing;
