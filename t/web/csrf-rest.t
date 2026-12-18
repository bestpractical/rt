use strict;
use warnings;

use RT::Test::REST2 tests => undef;
use HTTP::Request::Common;
use JSON qw(encode_json);

my ($baseurl, $m) = RT::Test->started_ok;

# Get a non-REST session
diag "Standard web session";
ok $m->login, 'logged in';
$m->content_contains("RT at a glance", "Get full UI content");

# Requesting a REST page should be fine, as we have a Referer
$m->post("$baseurl/REST/1.0/ticket/new", [
    format  => 'l',
]);
$m->content_like(qr{^id: ticket/new}m, "REST request with referrer");

# Removing the Referer header gets us an interstitial
$m->add_header(Referer => undef);
$m->post("$baseurl/REST/1.0/ticket/new", [
    format  => 'l',
    foo     => 'bar',
]);
$m->content_contains("Possible cross-site request forgery",
                 "REST request without referrer is blocked");

# But passing username and password lets us though
$m->post("$baseurl/REST/1.0/ticket/new", [
    user    => 'root',
    pass    => 'password',
    format  => 'l',
]);
$m->content_like(qr{^id: ticket/new}m, "REST request without referrer, but username/password supplied, is OK");

# And we can still access non-REST urls
$m->get("$baseurl");
$m->content_contains("RT at a glance", "Full UI is still available");


# Now go get a REST session
diag "REST session";
$m = RT::Test::Web->new;
$m->post("$baseurl/REST/1.0/ticket/new", [
    user    => 'root',
    pass    => 'password',
    format  => 'l',
]);
$m->content_like(qr{^id: ticket/new}m, "REST request to log in");

# Requesting that page again, with a username/password but no referrer,
# is fine
$m->add_header(Referer => undef);
$m->post("$baseurl/REST/1.0/ticket/new", [
    user    => 'root',
    pass    => 'password',
    format  => 'l',
]);
$m->content_like(qr{^id: ticket/new}m, "REST request with no referrer, but username/pass");

# And it's still fine without both referer and username and password,
# because REST is special-cased
$m->post("$baseurl/REST/1.0/ticket/new", [
    format  => 'l',
]);
$m->content_like(qr{^id: ticket/new}m, "REST request with no referrer or username/pass is special-cased for REST sessions");

# But the REST page can't request normal pages
$m->get("$baseurl");
$m->content_lacks("RT at a glance", "Full UI is denied for REST sessions");
$m->content_contains("This login session belongs to a REST client", "Tells you why");
$m->warning_like(qr/This login session belongs to a REST client/, "Logs a warning");

$m = RT::Test::Web->new;

my $victim = RT::Test->load_or_create_user( Name => 'victim', Password => 'password' );
ok( $victim->id, 'created victim user' );
RT::Test->add_rights( Principal => $victim, Right => 'SuperUser', Object => RT->System );

my $queue_id = RT::Test->load_or_create_queue( Name => 'General' )->id;

my $ticket_id;
{
    my $ticket = RT::Test->create_ticket( Queue => $queue_id, Subject => 'csrf target' );
    $ticket_id = $ticket->id;
}

ok( $m->login( 'victim', 'password' ), 'victim logged in to the web UI' );

# A cross-origin HTML form can emit multipart/form-data without a CORS
# preflight, so this is the request shape an attacker's page can actually send.
sub form_post {
    my ( $path, $payload, %args ) = @_;

    my %headers = %{ $args{headers} || {} };

    my $req = POST(
        $baseurl . $path,
        Content_Type => 'form-data',
        Content      => [ JSON => encode_json($payload) ],
        %headers,
    );
    $req->remove_header('Authorization') unless $headers{Authorization};

    my $agent = $args{agent} || $m;
    return $agent->simple_request($req);
}

sub comment_count {
    my $marker = shift;
    my $ticket = RT::Ticket->new( RT->SystemUser );
    $ticket->Load($ticket_id);
    my $txns  = $ticket->Transactions;
    my $count = 0;
    while ( my $txn = $txns->Next ) {
        $count++ if ( $txn->Content || '' ) =~ /\Q$marker\E/;
    }
    return $count;
}

diag 'off-site write';
{
    my $res = form_post(
        '/REST/2.0/ticket/' . $ticket_id . '/comment',
        { Content => 'OFFSITE-COMMENT', ContentType => 'text/plain' },
        headers => {
            Origin  => 'https://evil.example.net',
            Referer => 'https://evil.example.net/attack.html',
        },
    );
    is( $res->code,                       403, 'off-site cookie-authenticated comment is refused' );
    is( comment_count('OFFSITE-COMMENT'), 0,   'no comment recorded on the ticket' );
}

diag 'off-site user creation';
{
    my $res = form_post(
        '/REST/2.0/user',
        { Name => 'evil-priv', Password => 'hunter2hunter2', Privileged => 1 },
        headers => {
            Origin  => 'https://evil.example.net',
            Referer => 'https://evil.example.net/attack.html',
        },
    );
    is( $res->code, 403, 'off-site cookie-authenticated user creation is refused' );

    my $planted = RT::User->new( RT->SystemUser );
    $planted->Load('evil-priv');
    ok( !$planted->id, 'no user account created' );
}

diag 'write with no origin';
{
    my $res = form_post(
        '/REST/2.0/ticket/' . $ticket_id . '/comment',
        { Content => 'NO-ORIGIN-COMMENT', ContentType => 'text/plain' },
    );
    is( $res->code,                         403, 'cookie-authenticated write without Origin or Referer is refused' );
    is( comment_count('NO-ORIGIN-COMMENT'), 0,   'no comment recorded on the ticket' );
}

diag 'same-origin write';
{
    my $res = form_post(
        '/REST/2.0/ticket/' . $ticket_id . '/comment',
        { Content => 'SAME-ORIGIN-COMMENT', ContentType => 'text/plain' },
        headers => { Origin => $baseurl },
    );
    is( $res->code,                           201, 'same-origin cookie-authenticated comment still works' );
    is( comment_count('SAME-ORIGIN-COMMENT'), 1,   'comment recorded on the ticket' );
}

diag 'off-site read';
{
    my $req = GET( $baseurl . '/REST/2.0/ticket/' . $ticket_id, Origin => 'https://evil.example.net' );
    $req->remove_header('Authorization');
    my $res = $m->simple_request($req);
    is( $res->code, 200, 'off-site cookie-authenticated read is unaffected' );
}

diag 'off-site write with explicit credentials';
{
    RT::Test->add_rights(
        Principal => RT::Test::REST2->user,
        Right     => 'SuperUser',
        Object    => RT->System,
    );

    my $anon = RT::Test::Web->new;
    my $res  = form_post(
        '/REST/2.0/ticket/' . $ticket_id . '/comment',
        { Content => 'BASIC-AUTH-COMMENT', ContentType => 'text/plain' },
        agent   => $anon,
        headers => {
            Origin        => 'https://evil.example.net',
            Authorization => RT::Test::REST2->authorization_header,
        },
    );
    is( $res->code,                          201, 'cross-origin request with explicit credentials still works' );
    is( comment_count('BASIC-AUTH-COMMENT'), 1,   'comment recorded on the ticket' );
}

diag 'whitelisted origin';
{
    $m->no_warnings_ok;
    RT::Test->stop_server;
    RT->Config->Set( ReferrerWhitelist => 'partner.example.net:443' );
    ( $baseurl, $m ) = RT::Test->started_ok;
    ok( $m->login( 'victim', 'password' ), 'victim logged in again' );

    my $res = form_post(
        '/REST/2.0/ticket/' . $ticket_id . '/comment',
        { Content => 'WHITELISTED-COMMENT', ContentType => 'text/plain' },
        headers => { Origin => 'https://partner.example.net' },
    );
    is( $res->code,                           201, 'origin in ReferrerWhitelist is accepted' );
    is( comment_count('WHITELISTED-COMMENT'), 1,   'comment recorded on the ticket' );
}

diag 'referrer checking disabled';
{
    $m->no_warnings_ok;
    RT::Test->stop_server;
    RT->Config->Set( RestrictReferrer => 0 );
    ( $baseurl, $m ) = RT::Test->started_ok;
    ok( $m->login( 'victim', 'password' ), 'victim logged in again' );

    my $res = form_post(
        '/REST/2.0/ticket/' . $ticket_id . '/comment',
        { Content => 'UNRESTRICTED-COMMENT', ContentType => 'text/plain' },
        headers => { Origin => 'https://evil.example.net' },
    );
    is( $res->code,                            201, 'off-site request is accepted when RestrictReferrer is off' );
    is( comment_count('UNRESTRICTED-COMMENT'), 1,   'comment recorded on the ticket' );
}

done_testing;
