use strict;
use warnings;

use RT::Test tests => undef, config => 'Set($SimplifiedRecipients, 1);';

my ($baseurl, $agent) = RT::Test->started_ok;

my $url = $agent->rt_base_url;
diag "Running server at $url";

$agent->login('root' => 'password');
is( $agent->status, 200, "Fetched the page ok");
$agent->content_contains("Logout", "Found a logout link");

my ($ok, $msg);
my $ticket = RT::Ticket->new(RT->SystemUser);
my ($tv,$ttv,$tm) = $ticket->Create(
    Queue => 'General',
    Subject => "An Interesting Title",
);
ok($tv, "Ticket created");

my $cf = RT::CustomField->new(RT->SystemUser);
ok($cf, "RT::CustomField object initialized");
($ok, $msg) =  $cf->Create(
    Name        => 'My Custom Field',
    Queue       => '0',
    Description => 'A testing custom field',
    Type        => 'SelectSingle'
);
ok($ok, 'Global custom field created');
my $cf_id = $cf->Id;

#($ok, $msg) = $ticket->Load($tv);
#ok($ok, 'created a scrip') or diag "error: $msg";

$ticket->AddCustomFieldValue(Field => $cf->Id,  Value => '1');

diag "Create test scrip";
my $scrip = RT::Scrip->new(RT->SystemUser);
($ok, $msg) = $scrip->Create(
    Queue          => 'General',
    ScripAction    => 'User Defined',
    ScripCondition => 'User Defined',
    Template       => 'blank',
    CustomIsApplicableCode  => "return 1;",
    CustomPrepareCode       => "return 1;",
    CustomCommitCode        => "warn 'Commit should not run for PreviewScrips'; return 1;",
);
ok($ok, 'Scrip created');

$agent->get_ok( $url . "Ticket/Update.html?Action=Respond;id=$tv" );

diag "Confirm commit does not run for Preview Scrips";
$agent->post_ok( $url . "Helpers/PreviewScrips", {
    id                                               => $tv,
    "Object-RT::Ticket-$tv-CustomField-$cf_id-Value" => 'Test Value',
    UpdateType                                       => 'response',
    TxnRecipients                                    => 'root@localhost',
}, Content_Type => 'form-data' );
is( $agent->status, 200, "PreviewScrips returned 200");

diag 'The recipient preview helpers require ShowTicket';
{
    my $queue = RT::Test->load_or_create_queue( Name => 'Hidden Recipients' );
    ok( $queue && $queue->id, 'created queue' );

    my $replier = RT::Test->load_or_create_user(
        Name     => 'replier',
        Password => 'password',
    );
    ok( $replier && $replier->id, 'created replier' );

    # ReplyToTicket reaches the dry-run transaction and ShowOutgoingEmail the scrips preview.
    ok(
        RT::Test->set_rights(
            {   Principal => $replier,
                Object    => $queue,
                Right     => [ 'ReplyToTicket', 'ShowOutgoingEmail', 'SeeQueue' ],
            },
        ),
        'granted the replier ReplyToTicket, ShowOutgoingEmail and SeeQueue but not ShowTicket'
    );

    my @hidden_addresses = qw(
        hidden-requestor@example.com
        hidden-cc@example.com
        hidden-admincc@example.com
    );

    my $hidden = RT::Test->create_ticket(
        Queue     => $queue,
        Subject   => 'hidden watchers',
        Requestor => $hidden_addresses[0],
        Cc        => $hidden_addresses[1],
        AdminCc   => $hidden_addresses[2],
        Content   => 'hidden content',
    );
    ok( $hidden && $hidden->id, 'created ticket with watchers' );

    # Pass the helpers' other gates, so the checks below exercise ShowTicket and not an
    # earlier abort.
    my $hidden_as_replier = RT::Ticket->new( RT::CurrentUser->new($replier) );
    $hidden_as_replier->Load( $hidden->id );
    ok( !$hidden_as_replier->CurrentUserCanSee, 'replier cannot see the ticket' );
    ok( $hidden_as_replier->CurrentUserHasRight('ReplyToTicket'),
        'replier can still reply to the ticket' );
    ok( $hidden_as_replier->CurrentUserHasRight('ShowOutgoingEmail'),
        'replier satisfies the scrips preview right' );
    ok( RT->Config->Get( 'SimplifiedRecipients', RT::CurrentUser->new($replier) ),
        'SimplifiedRecipients is enabled' );

    # Without QuoteTransaction, ProcessUpdateMessage dies looking up the hidden first
    # transaction and the dry run renders no recipients.
    my $create_txn = $hidden->Transactions->First;
    ok( $create_txn && $create_txn->id, 'found the create transaction' );

    my $replier_agent = RT::Test::Web->new;
    ok( $replier_agent->login( 'replier', 'password' ), 'logged in as the replier' );

    for my $helper (qw(PreviewScrips ShowSimplifiedRecipients)) {
        $replier_agent->get_ok(
            "/Helpers/$helper?id=" . $hidden->id
                . '&UpdateType=response&QuoteTransaction=' . $create_txn->id,
            "requested the $helper helper"
        );
        $replier_agent->content_lacks( $_, "$helper does not disclose $_" )
            for @hidden_addresses;
        is( $replier_agent->content, '', "$helper renders nothing without ShowTicket" );
    }
}

done_testing();
