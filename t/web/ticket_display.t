use strict;
use warnings;

use RT::Test tests => undef;

my $queue = RT::Test->load_or_create_queue( Name => 'General' );

my $user = RT::Test->load_or_create_user(
    Name     => 'user',
    Password => 'password',
);

my $cf = RT::Test->load_or_create_custom_field( Name => 'test_cf', Queue => $queue->Name, Type => 'FreeformSingle' );
my $cf_form_id = 'Object-RT::Ticket--CustomField-'.$cf->Id.'-Value';
my $cf_test_value = "some string for test_cf $$";

my ( $baseurl, $m ) = RT::Test->started_ok;
ok(
    RT::Test->set_rights(
        { Principal => $user, Right => [qw(SeeQueue CreateTicket)] },
        { Principal => $user, Object => $queue, Right => [qw(SeeCustomField ModifyCustomField)] }
    ),
    'set rights'
);

ok $m->login( 'user', 'password' ), 'logged in as user';

diag "test ShowTicket right";
{

    $m->get_ok( '/Ticket/Create.html?Queue=' . $queue->id,
        'go to ticket create page' );
    my $form = $m->form_name('TicketCreate');
    $m->submit_form( fields => { Subject => 'ticket foo', $cf_form_id => $cf_test_value }, button => 'SubmitTicket' );

    my $ticket = RT::Test->last_ticket;
    ok( $ticket->id, 'ticket is created' );
    my $id = $ticket->id;

    $m->content_lacks( "Ticket $id created", 'created ticket' );
    $m->content_contains( "No permission to view newly created ticket #$id",
        'got no permission msg' );
    $m->warning_like( qr/No permission to view newly created ticket #$id/,
        'got no permission warning' );


    $m->goto_ticket($id, undef, HTTP::Status::HTTP_FORBIDDEN);
    is($m->status, HTTP::Status::HTTP_FORBIDDEN, 'No permission');
    $m->content_contains( "No permission to view ticket",
        'got no permission msg' );
    $m->warning_like( qr/No permission to view ticket/, 'got warning' );
    $m->title_is('RT Error');

    ok(
        RT::Test->add_rights(
            { Principal => $user, Right => [qw(ShowTicket)] },
        ),
        'add ShowTicket right'
    );

    $m->reload;

    $m->content_lacks( "No permission to view ticket", 'no error msg' );
    $m->title_is( "#$id: ticket foo", 'we can it' );
    $m->content_contains($cf_test_value, "Custom Field was submitted and saved");
}


my $watcher_queue = RT::Test->load_or_create_queue( Name => 'Watcher Rights' );
ok( $watcher_queue && $watcher_queue->id, 'created queue' );

my $replier = RT::Test->load_or_create_user(
    Name     => 'replier',
    Password => 'password',
);
ok( $replier && $replier->id, 'created replier' );

my $owner = RT::Test->load_or_create_user( Name => 'hidden-owner' );
ok( $owner && $owner->id, 'created owner' );

my $role_member = RT::Test->load_or_create_user( Name => 'hidden-role-member' );
ok( $role_member && $role_member->id, 'created role member' );

my $role = RT::CustomRole->new( RT->SystemUser );
my ( $ret, $msg ) = $role->Create( Name => 'Hidden Role', MaxValues => 1 );
ok( $ret, "created a single value custom role: $msg" );
( $ret, $msg ) = $role->AddToObject( $watcher_queue->id );
ok( $ret, "applied the custom role to the queue: $msg" );

# SeeQueue puts the custom role on the update form.
ok(
    RT::Test->set_rights(
        {   Principal => $replier,
            Object    => $watcher_queue,
            Right     => [ 'ReplyToTicket', 'SeeQueue' ],
        },
        {   Principal => $owner,
            Object    => $watcher_queue,
            Right     => [ 'OwnTicket', 'ShowTicket' ],
        },
    ),
    'granted the replier ReplyToTicket and SeeQueue but not ShowTicket'
);

my $ticket = RT::Test->create_ticket(
    Queue     => $watcher_queue,
    Subject   => 'hidden watchers',
    Requestor => 'hidden-requestor@example.com',
    Cc        => 'hidden-cc@example.com',
    AdminCc   => 'hidden-admincc@example.com',
    Owner     => $owner->id,
    Content   => 'hidden content',
);
ok( $ticket && $ticket->id, 'created ticket with watchers' );

( $ret, $msg ) = $ticket->AddWatcher(
    Type        => $role->GroupType,
    PrincipalId => $role_member->PrincipalId,
);
ok( $ret, "filled in the custom role: $msg" );

my @hidden_addresses = qw(
    hidden-requestor@example.com
    hidden-cc@example.com
    hidden-admincc@example.com
);

diag 'The ticket API withholds watcher addresses without ShowTicket';

my $ticket_as_replier = RT::Ticket->new( RT::CurrentUser->new($replier) );
$ticket_as_replier->Load( $ticket->id );
is( $ticket_as_replier->id, $ticket->id, 'loaded the ticket as the replier' );
ok( !$ticket_as_replier->CurrentUserCanSee, 'replier cannot see the ticket' );
ok( $ticket_as_replier->CurrentUserHasRight('ReplyToTicket'),
    'replier can still reply to the ticket' );

is( $ticket_as_replier->RequestorAddresses, undef, 'RequestorAddresses is withheld' );
is( $ticket_as_replier->CcAddresses,        undef, 'CcAddresses is withheld' );
is( $ticket_as_replier->AdminCcAddresses,   undef, 'AdminCcAddresses is withheld' );
is( $ticket_as_replier->Owner,              undef, 'the Owner field is withheld' );

ok( $m->login( 'replier', 'password', logout => 1 ), 'logged in as the replier' );

diag 'Ticket pages that render ticket data require ShowTicket';

for my $page (qw(/Ticket/History.html /Ticket/Modify.html /Ticket/ModifyAll.html
    /Ticket/ModifyPeople.html /Ticket/ModifyDates.html /Ticket/ModifyLinks.html
    /Ticket/Reminders.html /Ticket/Update.html /m/ticket/show /m/ticket/reply)) {
    $m->get( "$page?id=" . $ticket->id );
    is( $m->status, HTTP::Status::HTTP_FORBIDDEN,
        "$page denies a replier without ShowTicket" );
    $m->title_is( 'RT Error', "$page renders the error page" );
    $m->content_contains( 'No permission to view ticket',
        "$page explains why" );
    $m->warning_like( qr/No permission to view ticket/,
        "$page logged the denial" );
    $m->content_lacks( 'hidden watchers',
        "$page does not disclose the subject" );
    $m->content_lacks( 'hidden-role-member',
        "$page does not disclose the custom role member" );

    # hidden-owner is also an owner dropdown candidate; only "(Unchanged)" names this
    # ticket's owner.
    $m->content_lacks( 'hidden-owner (Unchanged)',
        "$page does not disclose the owner" );
    $m->content_lacks( $_, "$page does not disclose $_" )
        for @hidden_addresses;
}

done_testing();
