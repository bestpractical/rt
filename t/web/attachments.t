use strict;
use warnings;

use RT::Test tests => undef;
use File::Spec ();
use MIME::Entity;
use JSON ();
use utf8;

# Lower both caps before the server starts so the new values are picked up
# for the bulk-download section below.
RT->Config->Set( MaxBulkAttachmentCount     => 2  );
RT->Config->Set( MaxBulkAttachmentTotalSize => 30 );

use constant LogoFile => $RT::StaticPath .'/images/bpslogo.png';
use constant FaviconFile => $RT::StaticPath .'/images/favicon.png';
use constant TextFile => $RT::StaticPath .'/css/mobile.css';
use constant CalendarFile => RT::Test::get_relocatable_file( 'invite.ics', ( File::Spec->updir(), 'data' ) );

my ($url, $m) = RT::Test->started_ok;
ok $m->login, 'logged in';

my $queue = RT::Test->load_or_create_queue( Name => 'General' );
ok( $queue && $queue->id, "Loaded General queue" );

# Helper: create a ticket via SystemUser with an attachment whose MIME
# filename is $name. Returns ($ticket, $attachment_with_name).
sub _create_ticket_with_attachment {
    my (%args)   = @_;
    my $subject  = $args{Subject}  // 'attachment test';
    my $filename = $args{Filename} // 'foo.txt';

    my $mime = MIME::Entity->build(
        From    => 'test@example.com',
        Subject => $subject,
        Type    => 'text/plain',
        Data    => ['initial body'],
    );
    $mime->attach(
        Type     => 'text/plain',
        Filename => $filename,
        Data     => ["attachment body for $filename"],
    );

    my $ticket = RT::Test->create_ticket( Queue => $queue, Subject => $subject, MIMEObj => $mime );

    my $atts = RT::Attachments->new( RT->SystemUser );
    $atts->LimitByTicket( $ticket->Id );
    $atts->Limit( FIELD => 'Filename', VALUE => $filename );
    my $att = $atts->First;
    ok( $att && $att->Id, "found attachment $filename on ticket " . $ticket->Id );
    return ( $ticket, $att );
}

diag "create a ticket in full interface";
diag "w/o attachments";
{
    $m->goto_create_ticket( $queue );
    is($m->status, 200, "request successful");

    $m->form_name('TicketCreate');
    $m->content_contains("Create a new ticket", 'ticket create page');
    $m->click('SubmitTicket');
    is($m->status, 200, "request successful");

    $m->content_lacks('attachment-search', 'search/sort/filter controls are hidden when there are no attachments');
    $m->content_lacks('attachment-bulk-toggle', 'Bulk icon is hidden when there are no attachments');
}

diag "with one attachment";
{
    $m->goto_create_ticket( $queue );

    $m->form_name('TicketCreate');
    $m->field('Subject', 'Attachments test');
    $m->field('Attach',  LogoFile);
    $m->field('Content', 'Some content');

    $m->click('SubmitTicket');
    is($m->status, 200, "request successful");

    $m->content_contains('Attachments test', 'we have subject on the page');
    $m->content_contains('Some content', 'and content');
    ok( $m->find_link( text => 'bpslogo.png', url_regex => qr{Attachment/} ), 'page has the file link' );
    $m->content_contains('attachment-search', 'search/sort/filter controls are shown when there are attachments');
    $m->content_contains('attachment-bulk-toggle', 'Bulk icon is shown when there are attachments');
}

diag "with two attachments";
{
    $m->goto_create_ticket( $queue );

    $m->form_name('TicketCreate');
    $m->field('Attach',  LogoFile);
    $m->click('AddMoreAttach');
    is($m->status, 200, "request successful");

    $m->form_name('TicketCreate');
    $m->field('Attach',  FaviconFile);
    $m->field('Subject', 'Attachments test');
    $m->field('Content', 'Some content');

    $m->click('SubmitTicket');
    is($m->status, 200, "request successful");

    $m->content_contains('Attachments test', 'we have subject on the page');
    $m->content_contains('Some content', 'and content');
    ok( $m->find_link( text => 'bpslogo.png', url_regex => qr{Attachment/} ), 'page has the file link' );
    ok( $m->find_link( text => 'favicon.png', url_regex => qr{Attachment/} ), 'page has the file link' );
}

SKIP: {
    skip "delete attach function is ajaxified, no checkbox anymore", 8;

diag "with one attachment, but delete one along the way";
{
    $m->goto_create_ticket( $queue );

    $m->form_name('TicketCreate');
    $m->field('Attach',  LogoFile);
    $m->click('AddMoreAttach');
    is($m->status, 200, "request successful");

    $m->form_name('TicketCreate');
    $m->field('Attach',  FaviconFile);
    $m->tick( 'DeleteAttach', LogoFile );
    $m->field('Subject', 'Attachments test');
    $m->field('Content', 'Some content');

    $m->click('SubmitTicket');
    is($m->status, 200, "request successful");

    $m->content_contains('Attachments test', 'we have subject on the page');
    $m->content_contains('Some content', 'and content');
    ok( !$m->find_link( text => 'bpslogo.png', url_regex => qr{Attachment/} ), 'page lacks the file link' );
    ok( $m->find_link( text => 'favicon.png', url_regex => qr{Attachment/} ), 'page has the file link' );
}

diag "with one attachment, but delete one along the way";
{
    $m->goto_create_ticket( $queue );

    $m->form_name('TicketCreate');
    $m->field('Attach',  LogoFile);
    $m->click('AddMoreAttach');
    is($m->status, 200, "request successful");

    $m->form_name('TicketCreate');
    $m->tick( 'DeleteAttach', LogoFile );
    $m->click('AddMoreAttach');
    is($m->status, 200, "request successful");

    $m->form_name('TicketCreate');
    $m->field('Attach',  FaviconFile);
    $m->click('AddMoreAttach');
    is($m->status, 200, "request successful");

    $m->form_name('TicketCreate');
    $m->field('Subject', 'Attachments test');
    $m->field('Content', 'Some content');

    $m->click('SubmitTicket');
    is($m->status, 200, "request successful");

    $m->content_contains('Attachments test', 'we have subject on the page');
    $m->content_contains('Some content', 'and content');
    ok( !$m->find_link( text => 'bpslogo.png', url_regex => qr{Attachment/} ), 'page lacks the file link' );
    ok( $m->find_link( text => 'favicon.png', url_regex => qr{Attachment/} ), 'page has the file link' );
}

}

diag "reply to a ticket in full interface";
diag "with one attachment";
{
    my $ticket = RT::Test->create_ticket(
        Queue   => $queue,
        Subject => 'Attachments test',
        Content => 'Some content',
    );

    $m->goto_ticket( $ticket->id );
    $m->follow_link_ok({text => 'Reply'}, "reply to the ticket");
    $m->form_name('TicketUpdate');
    $m->field('Attach',  LogoFile);
    $m->field('UpdateContent', 'Message');
    $m->click('SubmitTicket');
    is($m->status, 200, "request successful");

    ok( $m->find_link( text => 'bpslogo.png', url_regex => qr{Attachment/} ), 'page has the file link' );
}

diag "with two attachments";
{
    my $ticket = RT::Test->create_ticket(
        Queue   => $queue,
        Subject => 'Attachments test',
        Content => 'Some content',
    );

    $m->goto_ticket( $ticket->id );
    $m->follow_link_ok({text => 'Reply'}, "reply to the ticket");
    $m->form_name('TicketUpdate');
    $m->field('Attach',  LogoFile);
    $m->click('AddMoreAttach');
    is($m->status, 200, "request successful");

    $m->form_name('TicketUpdate');
    $m->field('Attach',  FaviconFile);
    $m->field('UpdateContent', 'Message');
    $m->click('SubmitTicket');
    is($m->status, 200, "request successful");

    ok( $m->find_link( text => 'bpslogo.png', url_regex => qr{Attachment/} ), 'page has the file link' );
    ok( $m->find_link( text => 'favicon.png', url_regex => qr{Attachment/} ), 'page has the file link' );
}

SKIP: {
    skip "delete attach function is ajaxified, no checkbox anymore", 4;
diag "with one attachment, delete one along the way";
{
    my $ticket = RT::Test->create_ticket(
        Queue   => $queue,
        Subject => 'Attachments test',
        Content => 'Some content',
    );

    $m->goto_ticket( $ticket->id );
    $m->follow_link_ok({text => 'Reply'}, "reply to the ticket");
    $m->form_name('TicketUpdate');
    $m->field('Attach',  LogoFile);
    $m->click('AddMoreAttach');
    is($m->status, 200, "request successful");

    $m->form_name('TicketUpdate');
    $m->tick('DeleteAttach',  LogoFile);
    $m->field('Attach',  FaviconFile);
    $m->field('UpdateContent', 'Message');
    $m->click('SubmitTicket');
    is($m->status, 200, "request successful");

    ok( !$m->find_link( text => 'bpslogo.png', url_regex => qr{Attachment/} ), 'page lacks the file link' );
    ok( $m->find_link( text => 'favicon.png', url_regex => qr{Attachment/} ), 'page has the file link' );
}
}

diag "jumbo interface";
diag "with one attachment";
{
    my $ticket = RT::Test->create_ticket(
        Queue   => $queue,
        Subject => 'Attachments test',
        Content => 'Some content',
    );

    $m->goto_ticket( $ticket->id );
    $m->follow_link_ok({text => 'Jumbo'}, "jumbo the ticket");
    $m->form_name('TicketModifyAll');
    $m->field('Attach',  LogoFile);
    $m->field('UpdateContent', 'Message');
    $m->click('SubmitTicket');
    is($m->status, 200, "request successful");

    $m->goto_ticket( $ticket->id );
    ok( $m->find_link( text => 'bpslogo.png', url_regex => qr{Attachment/} ), 'page has the file link' );
}

diag "with two attachments";
{
    my $ticket = RT::Test->create_ticket(
        Queue   => $queue,
        Subject => 'Attachments test',
        Content => 'Some content',
    );

    $m->goto_ticket( $ticket->id );
    $m->follow_link_ok({text => 'Jumbo'}, "jumbo the ticket");
    $m->form_name('TicketModifyAll');
    $m->field('Attach',  LogoFile);
    $m->click('AddMoreAttach');
    is($m->status, 200, "request successful");

    $m->form_name('TicketModifyAll');
    $m->field('Attach',  FaviconFile);
    $m->field('UpdateContent', 'Message');
    $m->click('SubmitTicket');
    is($m->status, 200, "request successful");

    $m->goto_ticket( $ticket->id );
    ok( $m->find_link( text => 'bpslogo.png', url_regex => qr{Attachment/} ), 'page has the file link' );
    ok( $m->find_link( text => 'favicon.png', url_regex => qr{Attachment/} ), 'page has the file link' );
}

SKIP: {
    skip "delete attach function is ajaxified, no checkbox anymore", 4;
diag "with one attachment, delete one along the way";
{
    my $ticket = RT::Test->create_ticket(
        Queue   => $queue,
        Subject => 'Attachments test',
        Content => 'Some content',
    );

    $m->goto_ticket( $ticket->id );
    $m->follow_link_ok({text => 'Jumbo'}, "jumbo the ticket");
    $m->form_name('TicketModifyAll');
    $m->field('Attach',  LogoFile);
    $m->click('AddMoreAttach');
    is($m->status, 200, "request successful");

    $m->form_name('TicketModifyAll');
    $m->tick('DeleteAttach',  LogoFile);
    $m->field('Attach',  FaviconFile);
    $m->field('UpdateContent', 'Message');
    $m->click('SubmitTicket');
    is($m->status, 200, "request successful");

    $m->goto_ticket( $ticket->id );
    ok( !$m->find_link( text => 'bpslogo.png', url_regex => qr{Attachment/} ), 'page lacks the file link' );
    ok( $m->find_link( text => 'favicon.png', url_regex => qr{Attachment/} ), 'page has the file link' );
}
}

diag "bulk update";
diag "one attachment";
{
    my @tickets = RT::Test->create_tickets(
        {
            Queue   => $queue,
            Subject => 'Attachments test',
            Content => 'Some content',
        },
        {},
        {},
    );
    my $query = join ' OR ', map "id=$_", map $_->id, @tickets;
    $query =~ s/ /%20/g;
    $m->get_ok( $url . "/Search/Bulk.html?Query=$query&Rows=10" );

    $m->form_name('BulkUpdate');
    $m->field('Attach',  FaviconFile);
    $m->field('UpdateContent', 'Message');
    $m->submit;
    is($m->status, 200, "request successful");

    foreach my $ticket ( @tickets ) {
        $m->goto_ticket( $ticket->id );
        ok( !$m->find_link( text => 'bpslogo.png', url_regex => qr{Attachment/} ), 'page lacks the file link' );
        ok( $m->find_link( text => 'favicon.png', url_regex => qr{Attachment/} ), 'page has the file link' );
    }
}

diag "two attachments";
{
    my @tickets = RT::Test->create_tickets(
        {
            Queue   => $queue,
            Subject => 'Attachments test',
            Content => 'Some content',
        },
        {},
        {},
    );
    my $query = join ' OR ', map "id=$_", map $_->id, @tickets;
    $query =~ s/ /%20/g;
    $m->get_ok( $url . "/Search/Bulk.html?Query=$query&Rows=10" );

    $m->form_name('BulkUpdate');
    $m->field('Attach',  LogoFile);
    $m->click('AddMoreAttach');
    is($m->status, 200, "request successful");

    $m->form_name('BulkUpdate');
    $m->field('Attach',  FaviconFile);
    $m->field('UpdateContent', 'Message');
    $m->submit;
    is($m->status, 200, "request successful");

    foreach my $ticket ( @tickets ) {
        $m->goto_ticket( $ticket->id );
        ok( $m->find_link( text => 'bpslogo.png', url_regex => qr{Attachment/} ), 'page has the file link' );
        ok( $m->find_link( text => 'favicon.png', url_regex => qr{Attachment/} ), 'page has the file link' );
    }
}

SKIP: {
    skip "delete attach function is ajaxified, no checkbox anymore", 8;
diag "one attachment, delete one along the way";
{
    my @tickets = RT::Test->create_tickets(
        {
            Queue   => $queue,
            Subject => 'Attachments test',
            Content => 'Some content',
        },
        {},
        {},
    );
    my $query = join ' OR ', map "id=$_", map $_->id, @tickets;
    $query =~ s/ /%20/g;
    $m->get_ok( $url . "/Search/Bulk.html?Query=$query&Rows=10" );

    $m->form_name('BulkUpdate');
    $m->field('Attach',  LogoFile);
    $m->click('AddMoreAttach');
    is($m->status, 200, "request successful");

    $m->form_name('BulkUpdate');
    $m->tick('DeleteAttach',  LogoFile);
    $m->field('Attach',  FaviconFile);
    $m->field('UpdateContent', 'Message');
    $m->submit;
    is($m->status, 200, "request successful");

    foreach my $ticket ( @tickets ) {
        $m->goto_ticket( $ticket->id );
        ok( !$m->find_link( text => 'bpslogo.png', url_regex => qr{Attachment/} ), 'page lacks the file link' );
        ok( $m->find_link( text => 'favicon.png', url_regex => qr{Attachment/} ), 'page has the file link' );
    }
}
}

diag "self service";
diag "create with attachment";
{
    $m->get_ok( $url . "/SelfService/Create.html?Queue=". $queue->id );

    $m->form_name('TicketCreate');
    $m->field('Attach',  FaviconFile);
    $m->field('Subject', 'Subject');
    $m->field('Content', 'Message');
    ok($m->current_form->find_input('AddMoreAttach'), "more than one attachment");
    $m->click('SubmitTicket');
    is($m->status, 200, "request successful");

    ok( $m->find_link( text => 'favicon.png', url_regex => qr{Attachment/} ), 'page has the file link' );
}

diag "update with attachment";
{
    my $ticket = RT::Test->create_ticket(
        Queue   => $queue,
        Subject => 'Attachments test',
        Content => 'Some content',
    );

    $m->get_ok( $url . "/SelfService/Update.html?id=". $ticket->id );
    $m->form_name('TicketUpdate');
    $m->field('Attach',  FaviconFile);
    $m->field('UpdateContent', 'Message');
    ok($m->current_form->find_input('AddMoreAttach'), "more than one attachment");
    $m->click('SubmitTicket');
    is($m->status, 200, "request successful");

    ok( $m->find_link( text => 'favicon.png', url_regex => qr{Attachment/} ), 'page has the file link' );
}

diag "mobile ui";

diag "simple create + reply";
{
    $m->get_ok( $url . '/m/ticket/create?Queue=' . $queue->id );

    $m->form_name('TicketCreate');
    $m->field('Subject', 'Attachments test');
    $m->field('Attach',  LogoFile);
    $m->field('Content', 'Some content');
    $m->submit;
    is($m->status, 200, "request successful");

    $m->content_contains('Attachments test', 'we have subject on the page');
    $m->content_contains('bpslogo.png', 'page has file name');

    $m->follow_link_ok({text => 'Reply'}, "reply to the ticket");
    $m->form_name('TicketUpdate');
    $m->field('Attach',  LogoFile);
    $m->click('AddMoreAttach');
    is($m->status, 200, "request successful");

    $m->form_name('TicketUpdate');
    $m->field('Attach',  FaviconFile);
    $m->field('UpdateContent', 'Message');
    $m->click('SubmitTicket');
    is($m->status, 200, "request successful");

    $m->content_contains('bpslogo.png', 'page has file name');
    $m->content_contains('favicon.png', 'page has file name');
}


diag "check content type and content";
{
    $m->goto_create_ticket( $queue );

    $m->form_name('TicketCreate');
    $m->field('Attach',  LogoFile);
    $m->click('AddMoreAttach');
    is($m->status, 200, "request successful");

    $m->form_name('TicketCreate');
    $m->field('Attach',  TextFile);
    $m->field('Subject', 'Attachments test');
    $m->field('Content', 'Some content');

    $m->click('SubmitTicket');
    is($m->status, 200, "request successful");

    $m->content_contains('Attachments test', 'we have subject on the page');
    $m->content_contains('Some content', 'and content');
    ok( $m->find_link( text => 'bpslogo.png', url_regex => qr{Attachment/} ), 'page has the file link' );
    ok( $m->find_link( text => 'mobile.css', url_regex => qr{Attachment/} ), 'page has the file link' );

    $m->follow_link_ok( { url_regex => qr/Attachment\/\d+\/\d+\/bpslogo\.png/ } );
    is($m->response->header('Content-Type'), 'image/png', 'Content-Type of png lacks charset' );
    is($m->content_type, "image/png");
    is($m->content, RT::Test->file_content(LogoFile), "Binary content matches");
    $m->back;

    $m->follow_link_ok( { url_regex => qr/Attachment\/\d+\/\d+\/mobile\.css/ } );
    is( $m->response->header('Content-Type'),
        'text/css;charset=UTF-8',
        'Content-Type of text has charset',
    );
    is($m->content_type, "text/css");
    is($m->content, RT::Test->file_content(TextFile), "Text content matches");
}

diag "concurent actions";
my $m2 = RT::Test::Web->new;
ok $m2->login, 'second login';

diag "update and create";
{
    my $ticket = RT::Test->create_ticket(
        Queue   => $queue,
        Subject => 'Attachments test',
        Content => 'Some content',
    );

    $m2->goto_ticket( $ticket->id );
    $m2->follow_link_ok({text => 'Reply'}, "reply to the ticket");
    $m2->form_name('TicketUpdate');
    $m2->field('Attach',  LogoFile);
    $m2->click('AddMoreAttach');
    is($m2->status, 200, "request successful");

    $m->goto_create_ticket( $queue );

    $m->form_name('TicketCreate');
    $m->field('Attach',  FaviconFile);
    $m->field('Subject', 'Attachments test');
    $m->field('Content', 'Some content');
    $m->click('SubmitTicket');
    is($m->status, 200, "request successful");

    ok( !$m->find_link( text => 'bpslogo.png', url_regex => qr{Attachment/} ), 'page lacks the file link' );
    ok( $m->find_link( text => 'favicon.png', url_regex => qr{Attachment/} ), 'page has the file link' );

    $m2->form_name('TicketUpdate');
    $m2->click('SubmitTicket');
    ok( $m2->find_link( text => 'bpslogo.png', url_regex => qr{Attachment/} ), 'page has the file link' );
    ok( !$m2->find_link( text => 'favicon.png', url_regex => qr{Attachment/} ), 'page lacks the file link' );

}

diag "Calendar attachments";
{
    $m->goto_create_ticket($queue);

    $m->form_name('TicketCreate');
    $m->field( 'Attach',  CalendarFile );
    $m->field( 'Subject', 'Attachments test' );
    $m->field( 'Content', 'Some content' );
    $m->click('SubmitTicket');
    is( $m->status, 200, "request successful" );

    ok( $m->find_link( text => 'invite.ics', url_regex => qr{Attachment/} ), 'page has the file link' );
    my %headers = (
        'Type'          => 'Invitation to a meeting',
        'From'          => 'alice@example.com',
        'Subject'       => '测试标题',
        'Location'      => 'New York',
        'Starting'      => 'Wed Apr 19 04:00:00 2023 America/New_York',
        'Ending'        => 'Wed Apr 19 05:00:00 2023 America/New_York',
        'Attendees'     => 'alice@example.com, bob@example.com, richard@example.com',
        'Last Modified' => 'Wed Apr 19 03:39:19 2023',
    );

    for my $tag ( sort keys %headers ) {
        $m->text_contains("$tag: $headers{$tag}");
    }

    $m->content_contains( '<b><u>这是说明</u></b>', 'found html description' );
}

# Two 10-byte rows + one 25-byte row on a single ticket lets us exercise:
#   * over the count cap: 3 ids
#   * over the size cap via accumulation: 10 + 25 = 35 > 30 (count still ≤ 2)
#   * under both caps: 10 + 10 = 20 ≤ 30 (count 2 ≤ 2)
my $bulk_ticket = RT::Test->create_ticket( Queue => $queue->Name, Subject => 'bulk dl' );

my %sizes = ( 'one.txt' => 10, 'two.txt' => 10, 'big.txt' => 25 );
my ( @small_ids, $big_id );
for my $name ( sort keys %sizes ) {
    my $mime = MIME::Entity->build( Type => 'text/plain', Filename => $name, Data => [ 'x' x $sizes{$name} ] );
    my ($txn_id) = $bulk_ticket->AddAttachment( MIMEObj => $mime );
    ok( $txn_id, "added attachment $name" );

    my $atts = RT::Attachments->new( RT->SystemUser );
    $atts->Limit( FIELD => 'TransactionId', VALUE => $txn_id );
    my $att = $atts->First;
    if ( $name eq 'big.txt' ) { $big_id = $att->Id }
    else                      { push @small_ids, $att->Id }
}

diag 'Bulk download: requesting more attachments than MaxBulkAttachmentCount returns 413';
{
    my $query = join '&', map {"ids=$_"} @small_ids, $big_id;
    my $req   = $m->get( $url . "/Ticket/Attachment/Bulk?$query" );
    is( $req->code, 413, 'over the count cap returns 413 (HTTP_REQUEST_ENTITY_TOO_LARGE)' );
    like( $req->decoded_content, qr/maximum is 2/, 'response mentions the count cap' );

    $m->next_warning_like( qr/Bulk attachment download rejected:\s+requested 3 attachments, limit is 2/,
        'logged warning about exceeded count cap' );
    $m->next_warning_like( qr/Too many attachments selected \(maximum is 2\)/,
        'logged the Abort message as a warning' );
}

diag 'Bulk download: requesting attachments whose total bytes exceed MaxBulkAttachmentTotalSize returns 413';
{
    my $query = join '&', map {"ids=$_"} ( $small_ids[0], $big_id );
    my $req   = $m->get( $url . "/Ticket/Attachment/Bulk?$query" );
    is( $req->code, 413, 'over the size cap returns 413 (HTTP_REQUEST_ENTITY_TOO_LARGE)' );
    like( $req->decoded_content, qr/maximum total size of 30/, 'response mentions the size cap' );

    $m->next_warning_like( qr/Bulk attachment download rejected:\s+total size exceeds 30 bytes/,
        'logged warning about exceeded size cap' );
    $m->next_warning_like( qr/Selected attachments exceed the maximum total size of 30 bytes/,
        'logged the Abort message as a warning' );
}

diag 'Bulk download: under both caps returns a proper zip response';
{
    my $query = join '&', map {"ids=$_"} @small_ids;
    my $req   = $m->get( $url . "/Ticket/Attachment/Bulk?$query" );
    is( $req->code,                   200,               'under both caps returns 200' );
    is( $req->header('Content-Type'), 'application/zip', 'returns application/zip' );
    like( $req->header('Content-Disposition') // '',
        qr/attachment; filename=rt-attachments\.zip/, 'Content-Disposition is a zip attachment' );
}

diag 'ProcessTicketAttachments rejects DeleteAttachments from another ticket';
{
    my ($ticket_a) = _create_ticket_with_attachment( Filename => 'web_a.txt' );
    ( undef, my $att_b ) = _create_ticket_with_attachment( Filename => 'web_b.txt' );

    my $att_b_id = $att_b->Id;

    my $req = $m->post( $url . "/Helpers/TicketUpdate", { id => $ticket_a->Id, DeleteAttachments => $att_b_id }, );
    is( $req->code, 200, "cross-ticket DeleteAttachments POST returned 200" );

    my $data = JSON::from_json( $req->decoded_content );
    ok( $data && ref( $data->{actions} ) eq 'ARRAY', 'response has actions array' );
    my @actions = @{ $data->{actions} };
    ok( ( grep {/Invalid attachment #\Q$att_b_id\E/} @actions ), "actions include 'Invalid attachment #$att_b_id'" )
        or diag "actions: " . join( ' | ', @actions );

    my $check = RT::Attachment->new( RT->SystemUser );
    $check->Load($att_b_id);
    ok( $check->Id, 'cross-ticket attachment still exists after rejected delete' );
    is( $check->Filename, 'web_b.txt', 'cross-ticket attachment Filename unchanged' );
}

diag 'ProcessTicketAttachments rejects RenameAttachment-N from another ticket';
{
    my ($ticket_a) = _create_ticket_with_attachment( Filename => 'web_rename_a.txt' );
    ( undef, my $att_b ) = _create_ticket_with_attachment( Filename => 'web_rename_b.txt' );

    my $att_b_id = $att_b->Id;
    my $req      = $m->post(
        $url . "/Helpers/TicketUpdate",
        { id => $ticket_a->Id, "RenameAttachment-$att_b_id" => 'pwned.txt' },
    );
    is( $req->code, 200, "cross-ticket Rename POST returned 200" );

    my $data    = JSON::from_json( $req->decoded_content );
    my @actions = @{ $data->{actions} || [] };
    ok( ( grep {/Invalid attachment #\Q$att_b_id\E/} @actions ),
        "actions include 'Invalid attachment #$att_b_id' for cross-ticket rename" );

    my $check = RT::Attachment->new( RT->SystemUser );
    $check->Load($att_b_id);
    is( $check->Filename, 'web_rename_b.txt', 'cross-ticket attachment Filename unchanged' );
}

diag 'ProcessTicketAttachments rejects PinAttachments / UnpinAttachments from another ticket';
{
    my ($ticket_a) = _create_ticket_with_attachment( Filename => 'web_pin_a.txt' );
    my ( $ticket_b, $att_b ) = _create_ticket_with_attachment( Filename => 'web_pin_b.txt' );

    my $att_b_id = $att_b->Id;

    my $req = $m->post( $url . "/Helpers/TicketUpdate", { id => $ticket_a->Id, PinAttachments => $att_b_id }, );
    is( $req->code, 200, "cross-ticket Pin POST returned 200" );

    my $data    = JSON::from_json( $req->decoded_content );
    my @actions = @{ $data->{actions} || [] };
    ok( ( grep {/Invalid attachment #\Q$att_b_id\E/} @actions ),
        "cross-ticket Pin rejected with Invalid attachment message" );

    my @pinned_b = $ticket_b->PinnedAttachments;
    is( scalar @pinned_b, 0, 'ticket B has no pinned attachments after cross-ticket Pin attempt' );

    $req = $m->post( $url . "/Helpers/TicketUpdate", { id => $ticket_a->Id, UnpinAttachments => $att_b_id }, );
    is( $req->code, 200, "cross-ticket Unpin POST returned 200" );

    $data    = JSON::from_json( $req->decoded_content );
    @actions = @{ $data->{actions} || [] };
    ok( ( grep {/Invalid attachment #\Q$att_b_id\E/} @actions ),
        "cross-ticket Unpin rejected with Invalid attachment message" );
}

diag 'pinned attachment renders a trailing pin indicator';
{
    my ( $ticket, $att ) = _create_ticket_with_attachment( Filename => 'web_pin_indicator.txt' );

    my ( $ok, $msg ) = $ticket->PinAttachment($att);
    ok( $ok, "pinned attachment: " . ( $msg // '' ) );

    $m->get_ok( $url . "/Ticket/Display.html?id=" . $ticket->Id, 'loaded ticket display' );

    my $row = $m->dom->at('tr.attachment-pinned[data-name="web_pin_indicator.txt"]');
    ok( $row, 'pinned attachment row has the attachment-pinned class' );

    my $pin = $row->at('td.attachment-pin-indicator svg.bi-pin');
    ok( $pin, 'pinned row shows the pin icon in a dedicated cell' );
    is( $pin->attr('aria-label'), 'Pinned', 'pin indicator is labeled "Pinned" for assistive tech' );
}

diag 'unpinned attachment renders no pin indicator';
{
    my ( $ticket, $att ) = _create_ticket_with_attachment( Filename => 'web_nopin_indicator.txt' );

    $m->get_ok( $url . "/Ticket/Display.html?id=" . $ticket->Id, 'loaded ticket display' );

    my $row = $m->dom->at('tr[data-name="web_nopin_indicator.txt"]');
    ok( $row, 'found the unpinned attachment row' );
    ok( !( ( $row->attr('class') // '' ) =~ /attachment-pinned/ ),
        'unpinned row lacks the attachment-pinned class' );
    ok( !$row->at('svg.bi-pin'), 'unpinned row has no pin indicator' );

    my $cb = $row->at('input.attachment-select');
    ok( $cb, 'found the select checkbox for the attachment' );
    is( $cb->attr('aria-label'), 'Select web_nopin_indicator.txt',
        'checkbox is labeled with the filename for assistive tech' );
}

diag 'widget renders both sort controls and the collapsible search';
{
    my ( $ticket, $att ) = _create_ticket_with_attachment( Filename => 'web_mobile_controls.txt' );

    $m->get_ok( $url . "/Ticket/Display.html?id=" . $ticket->Id, 'loaded ticket display' );

    my $widget = $m->dom->at('.titlebox.ticket-info-attachments');
    ok( $widget, 'found the attachments titlebox' );

    is( $widget->find('select.attachment-sort option')->size, 8, 'full sort select has 8 options' );
    is( $widget->find('.attachment-sort-menu .attachment-sort-option')->size,
        8, 'compact sort menu has 8 options' );

    my $toggle = $widget->at('.attachment-search-input .attachment-search-toggle');
    ok( $toggle, 'search has the glass toggle' );
    is( $toggle->attr('role'),     'button', 'glass toggle has the button role' );
    is( $toggle->attr('tabindex'), '0',      'glass toggle is keyboard focusable' );
    is( $toggle->attr('aria-label'),        'Search',          'glass toggle starts with the plain label' );
    is( $toggle->attr('data-label-active'), 'Search (active)', 'glass toggle carries the active label to switch to' );
    ok( $toggle->at('svg.bi-search'),      'glass toggle has the outline glass' );
    ok( $toggle->at('svg.bi-search-fill'), 'glass toggle has the filled glass for an active search' );

    my $close = $widget->at('.attachment-search-input .attachment-search-close');
    ok( $close, 'search has the close icon' );
    is( $close->attr('role'), 'button', 'close icon has the button role' );
    ok( !$close->at('svg[data-bs-toggle="tooltip"]'), 'close icon has no tooltip' );

    my $filter_toggle = $widget->at('.attachment-filter-toggle');
    ok( $filter_toggle, 'found the type filter toggle' );
    ok( !( ( $filter_toggle->attr('class') // '' ) =~ /\battachment-filter-active\b/ ),
        'type filter starts inactive' );
    is( $filter_toggle->attr('data-bs-title'),     'Type Filter',          'one tooltip, on the toggle, with the plain label' );
    is( $filter_toggle->attr('data-label-active'), 'Type Filter (active)', 'toggle carries the active label to switch to' );

    my $filter = $filter_toggle->at('a.attachment-filter');
    is( $filter->attr('aria-label'), 'Type Filter', 'type filter starts with the plain label' );
    ok( $filter->at('svg.bi-funnel'),      'type filter has the outline funnel' );
    ok( $filter->at('svg.bi-funnel-fill'), 'type filter has the filled funnel for an active filter' );
    ok( !$filter->at('svg[data-bs-toggle="tooltip"]'), 'funnel icons carry no tooltips of their own' );
}

diag 'reply attachment picker keeps the full search and sort';
{
    my ( $ticket, $att ) = _create_ticket_with_attachment( Filename => 'web_picker_controls.txt' );

    $m->get_ok( $url . "/Ticket/Update.html?Action=Correspond&id=" . $ticket->Id, 'loaded reply page' );

    my $picker = $m->dom->at('#reuse-attachments .attachment-picker-toolbar');
    ok( $picker, 'found the attachment picker toolbar' );
    ok( $picker->at('input.attachment-search'), 'picker has the search input' );
    is( $picker->find('select.attachment-sort option')->size, 8, 'picker has the full sort select' );
    ok( !$picker->at('.attachment-search-toggle'), 'picker search has no glass toggle' );
    ok( !$picker->at('.attachment-search-close'),  'picker search has no close icon' );
    ok( !$picker->at('.attachment-sort-menu'),     'picker has no compact sort menu' );
    ok( $picker->at('svg.bi-search-fill'),         'picker search has the filled glass for an active search' );
}

diag "Image attachments are shown by SHA";
{
    my @tickets;
    for ( 1 .. 2 ) {
        my $mime = MIME::Entity->build(
            Type    => 'multipart/mixed',
            From    => 'root@localhost',
            Subject => 'SHA image',
        );
        $mime->attach( Type => 'text/plain', Data => 'Some content' );
        $mime->attach(
            Type        => 'image/png',
            Path        => LogoFile,
            Filename    => 'bpslogo.png',
            Disposition => 'inline',
            Encoding    => 'base64',
        );
        push @tickets, RT::Test->create_ticket( Queue => $queue, Subject => 'SHA image', MIMEObj => $mime );
    }

    my @shas;
    for my $ticket (@tickets) {
        my $attachments = $ticket->Attachments;
        $attachments->Limit( FIELD => 'ContentType', VALUE => 'image/png' );
        is( $attachments->Count, 1, 'Found the image attachment' );
        push @shas, $attachments->First->SHA;

        my $texts = $ticket->Attachments;
        $texts->Limit( FIELD => 'ContentType', VALUE => 'text/plain' );
        is( $texts->First->SHA, undef, 'Text attachment has no SHA' );
    }
    like( $shas[0], qr/^[0-9a-f]{64}$/, 'Image attachment has a SHA' );
    is( $shas[1], $shas[0], 'Identical images share the same SHA' );

    for my $ticket (@tickets) {
        $m->goto_ticket( $ticket->id );
        my $img = $m->dom->at('img[alt="bpslogo.png"]');
        ok( $img, 'Found the image in history' );
        is( $img->attr('src'), "Attachment/$shas[0]", 'Image is loaded by SHA' );
    }

    $m->get_ok("/Ticket/Attachment/$shas[0]");
    is( $m->content_type, 'image/png', 'Content-Type is image/png' );
    is( $m->content, RT::Test->file_content(LogoFile), 'Binary content matches' );

    RT::Test->load_or_create_user( Name => 'no-rights', Password => 'password', Privileged => 1 );
    my $m3 = RT::Test::Web->new;
    ok( $m3->login( 'no-rights', 'password' ), 'Logged in as user without rights' );
    $m3->get("/Ticket/Attachment/$shas[0]");
    is( $m3->status, 404, 'User who cannot see the ticket gets 404' );
    $m3->next_warning_like( qr/Attachment $shas[0] could not be loaded/, 'Got not found warning' );
}

diag "Calendar attachment with markup in the filename";
{
    # The filename is rendered as element text, so the payload needs no quote to break out of an
    # attribute.
    my $filename = q{<img src=x onerror=alert(1)>meeting.ics};
    my $calendar = RT::Test->file_content(CalendarFile);

    my $mail = <<"EOM";
From: root\@localhost
To: general\@example.com
Subject: Meeting invitation with markup in the filename
Message-ID: <calendar-filename\@example.com>
MIME-Version: 1.0
Content-Type: multipart/mixed; boundary="calendar-boundary"

--calendar-boundary
Content-Type: text/plain; charset="utf-8"

Please join us.

--calendar-boundary
Content-Type: text/calendar; charset="utf-8"
Content-Disposition: attachment; filename="$filename"

$calendar
--calendar-boundary--
EOM

    my ( $status, $id ) = RT::Test->send_via_mailgate($mail);
    is( $status >> 8, 0, 'mail gateway exited normally' );
    ok( $id, "created ticket #$id" );

    my $ticket = RT::Ticket->new( RT->SystemUser );
    $ticket->Load($id);
    is( $ticket->Id, $id, "loaded ticket #$id" );

    my $attachments = $ticket->Transactions->First->Attachments;
    my ($calendar_part) = grep { lc $_->ContentType eq 'text/calendar' } @{ $attachments->ItemsArrayRef };
    ok( $calendar_part, 'transaction has a text/calendar part' );
    is( $calendar_part->Filename, $filename, 'stored filename is the crafted filename' );

    $m->goto_ticket($id);

    my $span = $m->dom->at('div.downloadattachment span.downloadfilename');
    ok( $span, 'found the calendar download filename' );
    is( $span->text, $filename, 'filename renders as text, with its markup escaped' );
    is( $span->children->size, 0, 'filename produced no child elements' );
    is( $m->dom->find('div.downloadattachment img')->size,
        0, 'the crafted filename produced no img element' );
    $m->content_contains( '<span class="downloadfilename">&lt;img src=x onerror=alert&#40;1&#41;&gt;meeting.ics</span>',
        'filename markup is HTML-escaped in the raw response' );
}

done_testing;
