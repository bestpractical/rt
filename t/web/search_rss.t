use strict;
use warnings;

use URI::Escape;
use RT::Test tests => undef;
my ($baseurl, $agent) = RT::Test->started_ok;

my $ticket = RT::Ticket->new(RT->SystemUser);
for ( 1 .. 5 ) {
    $ticket->Create(
        Subject   => 'Ticket ' . $_,
        Queue     => 'General',
        Owner     => 'root',
        Requestor => 'rss@localhost',
    );
}

ok $agent->login('root', 'password'), 'logged in as root';

$agent->get_ok('/Search/Build.html');
$agent->form_name('BuildQuery');
$agent->field('idOp', '>');
$agent->field('ValueOfid', '0');
$agent->submit('DoSearch');
$agent->follow_link_ok({id => 'page-results'});

for ( 1 .. 5 ) {
    $agent->content_contains('Ticket ' . $_);
}

$agent->follow_link_ok( { text => 'RSS' } );
my $noauth_uri = $agent->uri;
is( $agent->content_type, 'application/rss+xml', 'content type' );
for ( 1 .. 5 ) {
    $agent->content_contains('Ticket ' . $_);
}
my $rss_content = $agent->content;

use XML::Simple;
my $rss = XML::Simple::XMLin( $rss_content );
is( scalar @{ $rss->{item} }, 5, 'item number' );
for ( 1 .. 5 ) {
    is( $rss->{item}[$_-1]{title}, 'Ticket ' . $_, 'title' . $_ );
}

# not login at all
my $agent_b = RT::Test::Web->new;
$agent_b->get_ok($noauth_uri);
is( $agent_b->content_type, 'application/rss+xml', 'content type' );
is( $agent_b->content, $rss_content, 'content' );
$agent_b->get_ok('/', 'back to homepage');
$agent_b->content_lacks( 'Logout', 'still not login' );

# lets login as another user
my $user_b = RT::Test->load_or_create_user(
    Name => 'user_b', Password => 'password',
);
ok $user_b && $user_b->id, 'loaded or created user';
$agent_b->login('user_b', 'password');
$agent_b->get_ok($noauth_uri);
is( $agent_b->content_type, 'application/rss+xml', 'content type' );
is( $agent_b->content, $rss_content, 'content' );
$agent_b->get_ok('/', 'back to homepage');
$agent_b->content_contains( 'Logout', 'still loggedin' );
$agent_b->content_contains( 'user_b', 'still loggedin as user_b' );

my $m = RT::Test::Web->new;

my $general = RT::Test->load_or_create_queue( Name => 'General' );
ok( $general->id, 'loaded the General queue' );

my $secret = RT::Test->load_or_create_queue( Name => 'Secret' );
ok( $secret->id, 'created a queue' );

for my $queue ( $general, $secret ) {
    my $ticket = RT::Ticket->new( RT->SystemUser );
    my ($id) = $ticket->Create( Queue => $queue->id, Subject => $queue->Name . ' ticket', Status => 'new' );
    ok( $id, 'created a ticket in ' . $queue->Name );
}

ok( $m->login( 'root', 'password' ), 'logged in as root' );

my $root = RT::User->new( RT->SystemUser );
$root->Load('root');
ok( $root->id, 'loaded root' );

my $broader = "Status = 'new'";

# With a shortener code the feed's auth string covers only the code, so the search has to
# come from the shortener rather than from the caller.
{
    $m->get_ok('/Search/Build.html');
    $m->submit_form_ok(
        {   form_name => 'BuildQuery',
            fields    => { QueueOp => '=', ValueOfQueue => 'General' },
            button    => 'AddClause'
        },
        'limited the search to the General queue'
    );
    $m->submit_form_ok( { form_name => 'BuildQuery', button => 'DoSearch' }, 'ran the search' );
    $m->follow_link_ok( { id        => 'page-results' } );
    $m->follow_link_ok( { text      => 'RSS' } );

    my $feed = $m->uri;
    like( $feed, qr{/NoAuth/rss/root/\w+/}, 'got an RSS feed URL for root' );
    like( $feed, qr{[?&]sc=\w+},            'the feed URL uses a shortener code' );

    is( $m->content_type, 'application/rss+xml', 'content type' );
    $m->content_contains( 'General ticket', 'the feed lists the General ticket' );
    $m->content_lacks( 'Secret ticket', 'the feed does not list the Secret ticket' );

    my $anon = RT::Test::Web->new;
    $anon->get_ok($feed);
    is( $anon->content_type, 'application/rss+xml', 'content type' );
    $anon->content_contains( 'General ticket', 'the bearer sees the General ticket' );
    $anon->content_lacks( 'Secret ticket', 'the bearer does not see the Secret ticket' );

    for my $query ( "Queue = 'Secret'", 'id > 0' ) {
        $anon->get_ok( $feed . '&Query=' . uri_escape_utf8($query) );
        is( $anon->content_type, 'application/rss+xml', 'content type' );
        $anon->content_lacks( 'Secret ticket', "Query=$query does not override the feed search" );
    }
}

# Query, Order, and OrderBy are signed as one concatenation, so a bearer could re-split it:
# keep a shorter valid prefix as the Query and push the rest into a sort argument.
{
    my $query = "Status = 'new' AND Queue = 'General'";
    my $anon  = RT::Test::Web->new;

    for my $sort (
        [ 'ASC|ASC|ASC|ASC', 'id|||' ],
        [ 'ASC',             'id' ],
        [ 'DESC|ASC',        'Priority|id' ],
        [ 'ASC||DESC|ASC',   'id||Priority|' ],
        )
    {
        my ( $order, $order_by ) = @$sort;
        my $signed    = $query . $order . $order_by;
        my $feed_path = '/NoAuth/rss/root/' . $root->GenerateAuthString($signed) . '/';

        $anon->get_ok( $feed_path . '?'
                . join( '&',
                    'Query=' . uri_escape_utf8($query),
                    'Order=' . uri_escape_utf8($order),
                    'OrderBy=' . uri_escape_utf8($order_by) ) );
        $anon->content_contains( 'General ticket', "feed sorted by $order_by still works" );
        $anon->content_lacks( 'Secret ticket', "feed sorted by $order_by stays scoped" );

        my ($tail) = $signed =~ /^\Q$broader\E(.*)$/s;
        for my $parked (qw(Order OrderBy)) {
            my %sort_arg = ( Order => '', OrderBy => '', $parked => $tail );
            $anon->get( $feed_path . '?'
                    . join( '&',
                        'Query=' . uri_escape_utf8($broader),
                        'Order=' . uri_escape_utf8( $sort_arg{Order} ),
                        'OrderBy=' . uri_escape_utf8( $sort_arg{OrderBy} ) ) );
            is( $anon->status, 404, "re-splitting into $parked is rejected with $order_by" );
            $anon->content_lacks( 'Secret ticket', "re-splitting into $parked does not widen it with $order_by" );
        }
    }
}

done_testing;
