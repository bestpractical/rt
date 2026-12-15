
use strict;
use warnings;

use RT::Test tests => undef;

my ($baseurl, $agent) = RT::Test->started_ok;

my $url = $agent->rt_base_url;

# get the top page
{
    $agent->get($url);
    is ($agent->status, 200, "Loaded a page");
}

# test a login
{
    $agent->login('root' => 'password');
    # the field isn't named, so we have to click link 0
    is( $agent->status, 200, "Fetched the page ok");
    $agent->content_contains("Logout", "Found a logout link");
}

{
    $agent->goto_create_ticket(1);
    is ($agent->status, 200, "Loaded Create.html");
    $agent->form_name('TicketCreate');
    my $string = Encode::decode("UTF-8","I18N Web Testing æøå");
    $agent->field('Subject' => "Ticket with utf8 body");
    $agent->field('Content' => $string);
    ok($agent->click('SubmitTicket'), "Created new ticket with $string as Content");
    $agent->content_contains($string, "Found the content");
    ok($agent->{redirected_uri}, "Did redirection");

    {
        my $ticket = RT::Test->last_ticket;
        my $content = $ticket->Transactions->First->Content;
        like(
            $content, qr{$string},
            'content is there, API check'
        );
    }
}

{
    $agent->goto_create_ticket(1);
    is ($agent->status, 200, "Loaded Create.html");
    $agent->form_name('TicketCreate');

    my $string = Encode::decode( "UTF-8","I18N Web Testing æøå");
    $agent->field('Subject' => $string);
    $agent->field('Content' => "Ticket with utf8 subject");
    ok($agent->click('SubmitTicket'), "Created new ticket with $string as Content");
    $agent->content_contains($string, "Found the content");
    ok($agent->{redirected_uri}, "Did redirection");

    {
        my $ticket = RT::Test->last_ticket;
        is(
            $ticket->Subject, $string,
            'subject is correct, API check'
        );
    }
}

$agent->get( $url."static/images/test.png" );
my $file = RT::Test::get_relocatable_file(
  File::Spec->catfile(
    qw(.. .. share static images test.png)
  )
);
is(
    length($agent->content),
    -s $file,
    "got a file of the correct size ($file)",
);

{
    my $queue = RT::Test->load_or_create_queue( Name => 'foo&bar' );
    $agent->goto_create_ticket( $queue->id );
    is( $agent->status, 200, "Loaded Create.html" );
    $agent->title_is('Create a new ticket in foo&bar');
}

diag "test custom field unique values";
{
    my $queue = RT::Test->load_or_create_queue( Name => 'General' );
    ok $queue && $queue->id, 'loaded or created queue';

    my $cf = RT::Test->load_or_create_custom_field(
        Name         => 'External ID',
        Queue        => 'General',
        Type         => 'FreeformSingle',
        UniqueValues => 1,
    );
    my $cf_id = $cf->Id;

    $agent->goto_create_ticket($queue);
    $agent->submit_form_ok(
        {
            form_name => 'TicketCreate',
            fields    => { Subject => 'Test unique values', "Object-RT::Ticket--CustomField-$cf_id-Value" => '123' },
            button    => 'SubmitTicket',
        },
        'Create ticket with cf value 123',
    );

    $agent->text_like(qr/Ticket \d+ created in queue/);
    my $ticket = RT::Test->last_ticket;
    is( $ticket->FirstCustomFieldValue($cf), 123, 'CF value is set' );

    $agent->goto_create_ticket($queue);
    $agent->submit_form_ok(
        {
            form_name => 'TicketCreate',
            fields    => { Subject => 'Test unique values', "Object-RT::Ticket--CustomField-$cf_id-Value" => '123' },
            button    => 'SubmitTicket',
        },
        'Create ticket with cf value 123',
    );
    $agent->text_contains("'123' is not a unique value");
    $agent->text_unlike(qr/Ticket \d+ created in queue/);

    $agent->submit_form_ok(
        {
            form_name => 'TicketCreate',
            fields    => { Subject => 'Test unique values', "Object-RT::Ticket--CustomField-$cf_id-Value" => '456' },
            button    => 'SubmitTicket',
        },
        'Create ticket with cf value 456'
    );
    $agent->text_like(qr/Ticket \d+ created in queue/);
    $ticket = RT::Test->last_ticket;
    is( $ticket->FirstCustomFieldValue($cf), 456, 'CF value is set' );
    my $ticket_id = $ticket->Id;

    $agent->follow_link_ok( { text => 'Jumbo' } );
    $agent->submit_form_ok(
        {
            form_name => 'TicketModifyAll',
            fields    => { "Object-RT::Ticket-$ticket_id-CustomField-$cf_id-Value" => '123' },
        },
        'Update ticket with cf value 123'

    );
    $agent->text_contains("'123' is not a unique value");
    $agent->text_lacks( 'External ID 456 changed to 123', 'Can not change to an existing value' );

    $agent->submit_form_ok(
        {

            form_name => 'TicketModifyAll',
            fields    => { "Object-RT::Ticket-$ticket_id-CustomField-$cf_id-Value" => '789' },
        },
        'Update ticket with cf value 789'
    );
    $agent->text_contains( 'External ID 456 changed to 789', 'Changed cf to a new value' );

    $agent->submit_form_ok(
        {

            form_name => 'TicketModifyAll',
            fields    => { "Object-RT::Ticket-$ticket_id-CustomField-$cf_id-Value" => '456' },
        },
        'Update ticket with cf value 456'
    );
    $agent->text_contains( 'External ID 789 changed to 456', 'Changed cf back to old value' );
}

diag "test ticket description";
{
    my $queue = RT::Test->load_or_create_queue( Name => 'General' );
    ok $queue && $queue->id, 'loaded or created queue';

    $agent->goto_create_ticket($queue);
    $agent->submit_form_ok(
        {   form_name => 'TicketCreate',
            fields    =>
                { Subject => 'Test Description', 'Description' => '<p>test</p>', DescriptionType => 'text/html' },
            button => 'SubmitTicket',
        },
        'Create ticket with description',
    );

    $agent->text_like(qr/Ticket \d+ created in queue/);
    my $ticket = RT::Test->last_ticket;
    is( $ticket->Description, '<p>test</p>', 'Description is set' );

    $agent->follow_link_ok( { text => 'Jumbo' } );
    $agent->content_contains('Additional details about this ticket');
    $agent->submit_form_ok(
        {   form_name => 'TicketModifyAll',
            fields    => { Description => '<p>test update</p>', DescriptionType => 'text/html' },
        },
        'Update ticket description'

    );
    $agent->text_contains( 'Description changed', 'Changed description' );
}

diag "Log in with an auth token";
{
    my $root  = RT::Test->load_or_create_user( Name => 'root' );
    my $token = RT::AuthToken->new( RT->SystemUser );
    my ( $id, $msg, $authstring ) = $token->Create( Owner => $root->Id, Description => 'web test token' );
    ok( $id, "Created auth token: $msg" );

    my $m = RT::Test::Web->new;
    $m->get( "$baseurl/", 'Authorization' => "token $authstring" );
    is( $m->status, 200, 'Requested / with an auth token' );
    ok( $m->dom->at( '#preferences .user[data-user-id="' . $root->Id . '"]' ), 'Logged in as root' );

    $m = RT::Test::Web->new;
    $m->get( "$baseurl/", 'Authorization' => 'token ' . join( '-', 1, $root->Id, '0' x 32 ) );
    $m->title_like( qr/Login/, 'Wrong secret is sent to the login page' );
    ok( !$m->dom->at('#preferences .user'), 'Wrong secret does not log in' );
}

done_testing;
