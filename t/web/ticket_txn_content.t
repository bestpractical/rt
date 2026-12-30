use strict;
use warnings;

use RT::Test;
use MIME::Entity;
use URI::Escape;
my $plain_file = File::Spec->catfile( RT::Test->temp_directory, 'attachment.txt' );
open my $plain_fh, '>', $plain_file or die $!;
print $plain_fh "this is plain content";
close $plain_fh;
my $plain_name = (File::Spec->splitpath($plain_file))[-1];

my $html_file = File::Spec->catfile( RT::Test->temp_directory, 'attachment.html' );
open my $html_fh, '>', $html_file or die $!;
print $html_fh "this is plain content";
close $html_fh;
my $html_name = (File::Spec->splitpath($html_file))[-1];

my ($baseurl, $m) = RT::Test->started_ok;
ok $m->login, 'logged in';

my $queue = RT::Queue->new(RT->Nobody);
my $qid = $queue->Load('General');
ok( $qid, "Loaded General queue" );

RT::Test->clean_caught_mails;

sub follow_parent_with_headers_link {
    my $m    = shift;
    my $link = $m->find_link(@_)->url;
    $link =~ s{/(\d+)$}{"/" . ($1-1)}e;  # get the parent attach
    $m->get_ok($link);
}

sub follow_with_headers_link {
    my $m    = shift;
    my $link = $m->find_link(@_)->url;
    $link =~ s{/\d+/(\d+)/.+$}{/WithHeaders/$1};   # frob into a with headers url
    $m->get_ok($link);
}

for my $type ( 'text/plain', 'text/html' ) {
    $m->form_name('CreateTicketInQueue');
    $m->field( 'Queue', $qid );
    $m->submit;
    is( $m->status, 200, "request successful" );
    $m->content_contains('Create a new ticket', 'ticket create page' );

    $m->form_name('TicketCreate');
    $m->field( 'Subject', 'with plain attachment' );
    $m->field( 'Attach',  $plain_file );
    $m->field( 'Content', 'this is main content' );
    $m->field( 'ContentType', $type ) unless $type eq 'text/plain';
    $m->click('SubmitTicket');
    is( $m->status, 200, "request successful" );
    $m->content_contains('with plain attachment',
        'we have subject on the page' );
    $m->content_contains('this is main content', 'main content' );
    ok( $m->find_link( text => $plain_name, url_regex => qr{Attachment/} ), 'download plain file link' );

    # Check for Message-IDs
    follow_parent_with_headers_link($m, url_regex => qr/Attachment\/WithHeaders\//, n => 1);
    $m->content_like(qr/^Message-ID:/im, 'create content has one Message-ID');
    $m->content_unlike(qr/^Message-ID:.+?Message-ID:/ism, 'but not two Message-IDs');
    $m->back;

    follow_with_headers_link($m, url_regex => qr/Attachment\/\d+\/\d+\/$plain_name/, n => 1);
    $m->content_unlike(qr/^Message-ID:/im, 'attachment lacks a Message-ID');
    $m->back;

    my ( $mail ) = RT::Test->fetch_caught_mails;
    like( $mail, qr/this is main content/, 'email contains main content' );
    # check the email link in page too
    $m->follow_link_ok( { url_regex => qr/ShowEmailRecord/ }, 'show the email outgoing' );
    $m->content_contains('this is main content', 'email contains main content');
    $m->back;

    $m->follow_link_ok( { text => 'Reply' }, "reply to the ticket" );
    $m->form_name('TicketUpdate');
    $m->field( 'Attach', $plain_file );
    $m->click('AddMoreAttach');
    is( $m->status, 200, "request successful" );

    $m->form_name('TicketUpdate');
    $m->field( 'Attach',        $html_file );
    # add UpdateCc so we can get email record
    $m->field( 'UpdateCc',      'rt-test@example.com' );
    $m->field( 'UpdateContent', 'this is main reply content' );
    $m->field( 'UpdateContentType', $type ) unless $type eq 'text/plain';
    $m->click('SubmitTicket');
    is( $m->status, 200, "request successful" );

    $m->content_contains("this is main reply content", 'main reply content' );
    ok( $m->find_link( text => $html_name, url_regex => qr{Attachment/} ), 'download html file link' );

    # Check for Message-IDs
    follow_parent_with_headers_link($m, url_regex => qr/Attachment\/WithHeaders\//, n => 2);
    $m->content_like(qr/^Message-ID:/im, 'correspondence has one Message-ID');
    $m->content_unlike(qr/^Message-ID:.+?Message-ID:/ism, 'but not two Message-IDs');
    $m->back;

    follow_with_headers_link($m, url_regex => qr/Attachment\/\d+\/\d+\/$plain_name/, n => 2);
    $m->content_unlike(qr/^Message-ID:/im, 'text/plain attach lacks a Message-ID');
    $m->back;

    follow_with_headers_link($m, url_regex => qr/Attachment\/\d+\/\d+\/$html_name/, n => 1);
    $m->content_unlike(qr/^Message-ID:/im, 'text/html attach lacks a Message-ID');
    $m->back;

    ( $mail ) = RT::Test->fetch_caught_mails;
    like( $mail, qr/this is main reply content/, 'email contains main reply content' );
    # check the email link in page too
    $m->follow_link_ok( { url_regex => qr/ShowEmailRecord/, n => 1 }, 'show the email outgoing' );
    $m->content_contains("this is main reply content", 'email contains main reply content');
    $m->back;
}

$m->goto_create_ticket( $qid );
$m->submit_form_ok(
    {
        form_name => 'TicketCreate',
        fields    => {
            Subject => 'with main body',
            Content => 'this is main body',
            Attach  => $plain_file,
        },
        button    => 'SubmitTicket',
    },
    'submit TicketCreate form'
);
$m->text_like( qr/Ticket \d+ created in queue/, 'ticket is created' );
ok( $m->find_link( text => $plain_name ), 'download plain file link' );
$m->follow_link_ok( { url_regex => qr/QuoteTransaction=/ }, 'reply the create transaction' );
my $form    = $m->form_name( 'TicketUpdate' );
my $content = $form->find_input( 'UpdateContent' );
like( $content->value, qr/this is main body/, 'has transaction content' );

$m->goto_create_ticket( $qid );
$m->submit_form_ok(
    {
        form_name => 'TicketCreate',
        fields    => {
            Subject => 'without main body',
            Attach  => $plain_file,
        },
        button    => 'SubmitTicket',
    },
    'submit TicketCreate form'
);
$m->text_like( qr/Ticket \d+ created in queue/, 'ticket is created' );
ok( $m->find_link( text => $plain_name ), 'download plain file link' );
$m->follow_link_ok( { url_regex => qr/QuoteTransaction=/ }, 'reply the create transaction' );
$form    = $m->form_name( 'TicketUpdate' );
$content = $form->find_input( 'UpdateContent' );
like( $content->value, qr/This transaction appears to have no content/, 'no transaction content' );

$m->goto_create_ticket( $qid );
$m->submit_form_ok(
    {
        form_name => 'TicketCreate',
        fields    => {
            Subject     => 'outlook plain quotes nested in html',
            ContentType => 'text/html',
            Content     => <<'EOF',
<div>On Tue Mar 01 18:29:22 2022, root wrote:
<blockquote>
<pre>
replied from outlook

________________________________________
From: root &lt;root@localhost&gt;
Sent: Tuesday, March 1, 2022 2:24 PM
To: rt
Subject: test mixed quotes

test

</pre>
</blockquote>
</div>

<p>test</p>
EOF
        },
        button    => 'SubmitTicket',
    },
    'submit TicketCreate form'
);
$m->text_like( qr/Ticket \d+ created in queue/, 'ticket is created' );
$m->content_contains(<<'EOF', 'stanza output' );
<div class="message-stanza closed"><blockquote>


<pre>
replied from outlook
</pre>
<div class="message-stanza open"><blockquote>
<pre>
________________________________________
From: root &lt;root@localhost&gt;
Sent: Tuesday, March 1, 2022 2:24 PM
To: rt
Subject: test mixed quotes

test

</pre>

</blockquote>
</div></blockquote></div></div>
EOF

$m->goto_create_ticket( $qid );
$m->submit_form_ok(
    {
        form_name => 'TicketCreate',
        fields    => {
            Subject     => 'outlook plain quotes nested in html',
            ContentType => 'text/html',
            Content     => <<'EOF',
This is what they typed
<blockquote>
This is what they replied to
<div><br>
-------- Forwarded Message --------
This is the original forwarded email
</div>
</blockquote>
EOF
        },
        button    => 'SubmitTicket',
    },
    'submit TicketCreate form'
);
$m->text_like( qr/Ticket \d+ created in queue/, 'ticket is created' );
$m->content_contains(<<'EOF', 'stanza output' );
<div class="message-stanza closed"><blockquote>

This is what they replied to

<div><br>
</div>
<div class="message-stanza open"><blockquote>
<div>-------- Forwarded Message --------
This is the original forwarded email
</div>

</blockquote>
</div></blockquote></div><hr class="clear"></div></div>
EOF

diag "Testing spaces in text content";
$m->goto_create_ticket( $qid );
$m->submit_form_ok(
    {
        form_name => 'TicketCreate',
        fields    => {
            Subject     => 'Multiple plain spaces',
            ContentType => 'text/plain',
            Content     => <<'EOF',
This is the first line.
This is a test with   multiple spaces.
EOF
        },
        button    => 'SubmitTicket',
    },
    'submit TicketCreate form'
);
$m->text_like( qr/Ticket \d+ created in queue/, 'ticket is created' );
$m->content_contains( q{This is the first line.<br />This is a test with &nbsp; multiple spaces.},
    'space is not collapsed' );

$m->goto_create_ticket( $qid );
$m->submit_form_ok(
    {
        form_name => 'TicketCreate',
        fields    => {
            Subject     => 'outlook plain quotes in pre nested in div',
            ContentType => 'text/html',
            Content     => <<'EOF',
<div>
<p>Thanks!</p><pre style="white-space:pre-wrap">Quoted:
________
From: root</pre>
</div>
EOF
        },
        button    => 'SubmitTicket',
    },
    'submit TicketCreate form'
);
$m->text_like( qr/Ticket \d+ created in queue/, 'ticket is created' );
$m->content_contains( qq{<pre>\nQuoted:\n</pre>}, 'former part is closed' );
$m->content_contains( qq{<div class="message-stanza closed"><pre>________\nFrom: root</pre>},
    'latter part is reopened' );

$m->goto_create_ticket( $qid );
$m->submit_form_ok(
    {
        form_name => 'TicketCreate',
        fields    => {
            Subject     => 'outlook plain quotes in div with attributes',
            ContentType => 'text/html',
            Content     => <<'EOF',
<div dir="ltr">Thanks!
-----Original Message-----
From: root</div>
EOF
        },
        button    => 'SubmitTicket',
    },
    'submit TicketCreate form'
);
$m->text_like( qr/Ticket \d+ created in queue/, 'ticket is created' );
$m->content_contains( qq{<div class="message-stanza"><div dir="ltr">Thanks!\n</div>}, 'former part is closed' );
$m->content_contains(
    qq{<div class="message-stanza closed"><div dir="ltr">-----Original Message-----\nFrom: root</div>},
    'latter part is reopened'
);

$m->goto_create_ticket( $qid );
$m->submit_form_ok(
    {
        form_name => 'TicketCreate',
        fields    => {
            Subject     => 'outlook plain quotes after html quotes',
            ContentType => 'text/html',
            Content     => <<'EOF',
<div>This is what they typed
<blockquote>This is what they replied to</blockquote>
________
From: root</div>
EOF
        },
        button    => 'SubmitTicket',
    },
    'submit TicketCreate form'
);
$m->text_like( qr/Ticket \d+ created in queue/, 'ticket is created' );
$m->content_contains( qq{<div class="message-stanza closed">________\nFrom: root</div>},
    'no extra div for the element opened in a previous stanza' );

diag "multipart/related with a text/plain root (no text/html) must still display the body";
{
    my $path
        = RT::Test::get_relocatable_file( 'multipart-related-text-plain', ( File::Spec->updir(), 'data', 'emails' ) );
    my $email = RT::Test->file_content($path);

    my ( $status, $id ) = RT::Test->send_via_mailgate($email);
    is( $status >> 8, 0, 'mail gateway exited normally' );
    ok( $id, "created ticket #$id from multipart/related message" );

    my $ticket = RT::Ticket->new( RT->SystemUser );
    $ticket->Load($id);
    is( $ticket->Id, $id, "loaded ticket #$id" );

    # Confirm the message really has the structure under test before asserting
    # on how it is displayed.
    my $txn = $ticket->Transactions->First;
    my $top = $txn->Attachments->First;
    is( lc $top->ContentType, 'multipart/related', 'top-level part is multipart/related' );

    my %child_types = map { lc( $_->ContentType ) => 1 }
        grep { $_->Parent == $top->Id } @{ $txn->Attachments->ItemsArrayRef };
    ok( $child_types{'text/plain'}, 'has a text/plain child part' );
    ok( !$child_types{'text/html'}, 'has no text/html child part' );

    $m->get_ok( "/Ticket/History.html?id=$id", 'fetched ticket history' );

    my @bodies = $m->dom->find('div.messagebody')->map('all_text')->each;
    ok( ( grep {/UNIQUEPLAINBODY/} @bodies ), 'text/plain body of the multipart/related message is displayed inline' )
        or diag "Rendered message bodies: " . join( '||', @bodies );
}

# Returns the concatenated text of every rendered message body for a ticket.
sub history_bodies {
    my $tid = shift;
    $m->get_ok( "/Ticket/History.html?id=$tid", "fetched history for #$tid" );
    return join '||', $m->dom->find('div.messagebody')->map('all_text')->each;
}

# Used by both the PreferRichText on/off cases below.
my $alt_id;

diag "nested multipart/alternative -> multipart/related(html): exactly one textual part renders";
{
    # The common MUA structure (Outlook, Apple Mail, Gmail):
    #   multipart/alternative
    #     text/plain          # plain downgrade
    #     multipart/related
    #       text/html         # composed rich body
    #       image/png         # inline CID image
    # The text/html part's direct parent is the multipart/related.  RT must
    # show exactly one textual part, never both (the "duplicate message"
    # regression fixed in 4a38585f75) and never neither.  With PreferRichText
    # on (the default) the rich body wins.
    my $path = RT::Test::get_relocatable_file( 'multipart-alternative-related-html',
        ( File::Spec->updir(), 'data', 'emails' ) );
    my $email = RT::Test->file_content($path);

    my ( $status, $id ) = RT::Test->send_via_mailgate($email);
    is( $status >> 8, 0, 'mail gateway exited normally' );
    ok( $id, "created ticket #$id from nested alternative/related message" );
    $alt_id = $id;

    my $bodies = history_bodies($id);
    like( $bodies, qr/HTMLBODYMARKER/, 'PreferRichText on: text/html body is displayed' );
    unlike( $bodies, qr/PLAINDOWNGRADEMARKER/, 'PreferRichText on: text/plain downgrade is suppressed (no duplicate)' );
}

diag "same message with PreferRichText off: the plain downgrade wins";
{
    # PreferRichText is overridable, so flip it via the user preference rather
    # than restarting the server with a new system config.
    my $root = RT::User->new( RT->SystemUser );
    $root->Load('root');
    my ( $ok, $msg ) = $root->SetPreferences( RT->System, { PreferRichText => 0 } );
    ok( $ok, "set root's PreferRichText preference to 0" ) or diag $msg;

    my $bodies = history_bodies($alt_id);
    like( $bodies, qr/PLAINDOWNGRADEMARKER/, 'PreferRichText off: text/plain downgrade is displayed' );
    unlike( $bodies, qr/HTMLBODYMARKER/, 'PreferRichText off: text/html body is suppressed (no duplicate)' );
}

$m->no_warnings_ok;

my $breakout = '" data-rtprobe="1';
my $scheme   = 'javascript:window.rtprobe=1//';

my $history_queue = RT::Test->load_or_create_queue( Name => 'General' );
ok( $history_queue->id, 'loaded the General queue' );

my $requestor = RT::Test->load_or_create_user( Name => 'requestor', Password => 'password', Privileged => 0 );
ok( $requestor->id, 'created the unprivileged user who reads self service' );

ok( RT::Test->set_rights(
        {   Principal => $requestor,
            Object    => $history_queue,
            Right     => [qw(SeeQueue ShowTicket)],
        },
    ),
    'granted the unprivileged user enough rights to read the ticket'
);

my $mime = MIME::Entity->build(
    Type    => 'multipart/mixed',
    From    => 'requestor@example.com',
    Subject => 'renderer paths',
);
$mime->attach( Type => 'text/plain', Data => 'the message' );

# the inline image is rendered from the attachment path the renderer is given
$mime->attach(
    Type        => 'image/gif',
    Filename    => 'pixel.gif',
    Disposition => 'inline',
    Encoding    => 'base64',
    Data        => pack( 'H*',
        '47494638396101000100800000ffffff00000021f90401000000002c00000000010001000002024401003b' ),
);

my $ticket = RT::Ticket->new( RT->SystemUser );
my ( $ticket_id, $txn_id, $msg ) = $ticket->Create(
    Queue   => $history_queue->id,
    Subject => 'renderer paths',
    MIMEObj => $mime,
);
ok( $ticket_id, "created the ticket under test: $msg" );
ok( $txn_id,    'and got its create transaction' );

my $attachments = RT::Attachments->new( RT->SystemUser );
$attachments->Limit( FIELD => 'TransactionId', VALUE => $txn_id );
$attachments->Limit( FIELD => 'ContentType',   VALUE => 'image/gif' );
my $image = $attachments->First;
ok( $image->id, 'found the image part' );
my $image_sha = $image->SHA;
ok( $image_sha, 'and the image is served by its SHA' );

my $web_path = RT->Config->Get('WebPath');
my $txn_page = "/Transaction/Display.html?id=$txn_id";

diag 'a link base that is not a path into RT';
{
    for my $arg (qw(DisplayPath AttachmentPath UpdatePath ForwardPath EmailRecordPath EncryptionPath)) {
        for my $payload ( $scheme, $breakout ) {
            $m->get_ok( $txn_page . "&$arg=" . uri_escape($payload) );
            no_probe( $m, "$arg carrying '$payload'" );

            is( permalink($m)->attr('href'),
                "$web_path/Transaction/Display.html?id=$txn_id",
                'the discarded display path leaves the permalink the renderer builds'
            ) if $arg eq 'DisplayPath';

            is( $m->dom->at('div.messagebody img')->attr('src'),
                "$web_path/Ticket/Attachment/$image_sha",
                'the discarded attachment path leaves the image the one the renderer builds'
            ) if $arg eq 'AttachmentPath';

            logged_drop( $m, $arg );
        }
    }
}

diag 'the reverse order link of the history header';
{
    for my $payload ( $scheme, $breakout ) {
        $m->get_ok( $txn_page . '&SingleTransaction=0&ReverseHistoryOrderLink=' . uri_escape($payload) );
        no_probe( $m, "ReverseHistoryOrderLink carrying '$payload'" );
        ok( !$m->dom->at('a[href*="rtprobe"]'), 'and no link carries it either' );

        my $reverse = $m->dom->at('a[href*="ReverseTxns"]');
        ok( $reverse, 'the header still offers to reverse the history' );
        like( $reverse ? $reverse->attr('href') : '',
            qr{^\?ForceShowHistory=1;ReverseTxns=(?:ASC|DESC);id=$txn_id\#},
            'the discarded link leaves the one the header builds for itself'
        );

        logged_drop( $m, 'ReverseHistoryOrderLink' );
    }
}

diag 'a link base whose entities decode to a protocol relative URL';
{
    # this passes the internal path check, and only becomes a host if the browser
    # gets the entities unescaped
    my $entities = '&#47;&#47;evil.example';

    $m->get_ok( $txn_page . '&AttachmentPath=' . uri_escape($entities) );

    my $src = $m->dom->at('div.messagebody img')->attr('src');
    is( $src, "$entities/$image_sha",
        'the entities stay text in the image source' );
    unlike( $src, qr{^//}, 'so the reader fetches no image from another host' );

    $m->get_ok( $txn_page . '&SingleTransaction=0&ReverseHistoryOrderLink=' . uri_escape($entities) );

    my $reverse = $m->dom->at('a[href*="evil.example"]');
    ok( $reverse, 'the header renders the reverse order link it was handed' );
    my $href = $reverse ? $reverse->attr('href') : '';
    like( $href, qr{^\Q$entities\E}, 'with its entities left as text' );
    unlike( $href, qr{^//}, 'so the option navigates nowhere off site' );
}

diag 'the same from the self service page';
{
    my $self_service = RT::Test::Web->new;
    ok( $self_service->login( 'requestor', 'password' ), 'logged in as the unprivileged user' );

    my $page = "/SelfService/Transaction/Display.html?id=$txn_id";

    for my $arg (qw(DisplayPath AttachmentPath)) {
        for my $payload ( $scheme, $breakout ) {
            $self_service->get_ok( $page . "&$arg=" . uri_escape($payload) );
            no_probe( $self_service, "$arg carrying '$payload' in self service" );

            is( permalink($self_service)->attr('href'),
                "$web_path/SelfService/Transaction/Display.html?id=$txn_id",
                "$payload is discarded for a self service reader too"
            ) if $arg eq 'DisplayPath';

            is( $self_service->dom->at('div.messagebody img')->attr('src'),
                "$web_path/SelfService/Attachment/$image_sha",
                'and the image comes from the self service attachment path'
            ) if $arg eq 'AttachmentPath';

            logged_drop( $self_service, $arg );
        }
    }
}

sub permalink {
    my $agent = shift;
    my $link  = $agent->dom->at(qq{a[name="txn-$txn_id"]});
    ok( $link, 'the transaction has a permalink' );
    return $link;
}

# get_warnings drains the server's warnings, which also keeps these out of the
# end-of-test warnings check
sub logged_drop {
    my $agent = shift;
    my $arg   = shift;

    my @warnings = $agent->get_warnings;
    ok( scalar grep { /^Ignoring $arg that is not an internal path/ } @warnings,
        "the renderer logged that it discarded $arg" );
    ok( !scalar grep { /uninitialized value/ } @warnings,
        "and rendered the page without $arg instead of warning about it" );
}

sub no_probe {
    my $agent = shift;
    my $what  = shift;

    ok( !$agent->dom->at('[data-rtprobe]'), "$what injects no attribute or element" );
    ok( !$agent->dom->at('[href^="javascript:"], [src^="javascript:"]'),
        "$what leaves no javascript: URL in the page" );
}

diag 'Description changes are shown in history scrubbed';
{
    my $ticket = RT::Ticket->new( RT->SystemUser );
    my ($id) = $ticket->Create(
        Queue       => $queue->Id,
        Subject     => 'Description history rendering',
        Description => '<p>Original</p>',
    );
    ok( $id, "created ticket #$id" );

    my ( $ret, $msg ) = $ticket->SetDescription('<p>Updated</p><img src="x" onerror="console.log(1)">');
    ok( $ret, "changed the description: $msg" );

    my $txns = $ticket->Transactions;
    $txns->Limit( FIELD => 'Type',  VALUE => 'Set' );
    $txns->Limit( FIELD => 'Field', VALUE => 'Description' );
    is( $txns->Count, 1, 'exactly one Description transaction' );

    my $txn = $txns->First;

    $m->get_ok( $baseurl . "/Views/Ticket/Widgets/Display/History?id=$id" );

    my $details = $m->dom->at( 'div#txn-' . $txn->Id . '-details' );
    ok( $details, 'found the details block for the Description transaction' );

    # The block holds a From row, a To row, and a placeholder row the Changes diff
    # is loaded into, so key the values by their label rather than by position.
    my %value_for = map { $_->at('div.label')->text =~ s/:\s*$//r => $_->at('div.value')->content }
        $details->find('div.row')->each;

    is( $value_for{From}, '<p>Original</p>',     'From value is the scrubbed previous description' );
    is( $value_for{To},   '<p>Updated</p><img>', 'To value is the scrubbed new description' );

    unlike( $details->to_string, qr/onerror/, 'no event handler attribute reaches the rendered history' );
}

done_testing;
