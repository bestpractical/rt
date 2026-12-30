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

for my $page (qw(/Ticket/History.html /Ticket/ModifyAll.html /Ticket/ModifyPeople.html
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

diag 'The inline edit views require ShowTicket';

# 6.0 replaced Modify.html, ModifyDates.html and ModifyLinks.html with inline
# editing, served from /Views. A user who can see the ticket gets the same
# views with the ticket data in them, so the denials below are not vacuous.
my $seer = RT::Test->load_or_create_user(
    Name     => 'seer',
    Password => 'password',
);
ok( $seer && $seer->Id, 'created a user who can see the ticket' );
ok( $seer->PrincipalObj->GrantRight( Object => $watcher_queue, Right => $_ ), "granted the seer $_" )
    for qw(ShowTicket SeeQueue);

my $seer_m = RT::Test::Web->new;
ok( $seer_m->login( 'seer', 'password' ), 'logged in as the seer' );

my $id    = $ticket->Id;
my %views = (
    "/Views/Ticket/Widgets/Display/People?id=$id"                   => [ 'hidden-role-member', 'hidden-owner' ],
    "/Views/Ticket/EditPeopleInline?id=$id"                         => [ 'hidden-role-member', 'hidden-owner' ],
    "/Views/Ticket/ShowPeople?id=$id"                               => [ 'hidden-role-member', 'hidden-owner' ],
    "/Views/Ticket/EditBasics?id=$id"                               => [ 'hidden-role-member', 'hidden-owner' ],
    "/Views/Ticket/Widgets/Update/Basics?id=$id"                    => [ 'hidden-role-member', 'hidden-owner' ],
    "/Views/Ticket/EditDates?id=$id"                                => [],
    "/Views/Ticket/Widgets/Display/Links?id=$id"                    => [],
    "/Views/Component/EditLinks?ObjectType=RT::Ticket&ObjectId=$id" => [],
);

for my $view ( sort keys %views ) {
    $seer_m->get_ok( $view, "the seer can load $view" );
    $seer_m->content_contains( $_, "$view shows the seer $_" ) for @{ $views{$view} };

    $m->get($view);
    is( $m->status, HTTP::Status::HTTP_FORBIDDEN, "$view denies a replier without ShowTicket" );
    $m->content_contains( 'Permission Denied', "$view explains why" );
    $m->warning_like( qr/Permission Denied/, "$view logged the denial" );
    $m->content_lacks( $_, "$view does not disclose $_" )
        for 'hidden watchers', 'hidden-role-member', 'hidden-owner', @hidden_addresses;
}

diag 'The calendar event popup requires ShowTicket';

# The popup names a reminder's ticket too, so a reminder the replier can see
# may identify a ticket they can't, but not show its subject.
my $visible_queue = RT::Test->load_or_create_queue( Name => 'Visible Reminders' );
ok( $visible_queue && $visible_queue->Id, 'created a queue the replier can see' );
ok( $_->[0]->PrincipalObj->GrantRight( Object => $visible_queue, Right => $_->[1] ),
    "granted @{[ $_->[0]->Name ]} $_->[1] on the visible queue" )
    for map { my $user = $_; map { [ $user, $_ ] } qw(ShowTicket SeeQueue) } $replier, $seer;

my ( $reminder_id, $reminder_msg ) = $ticket->Reminders->Add( Subject => 'visible reminder' );
ok( $reminder_id, "added a reminder: $reminder_msg" );
my $reminder = RT::Ticket->new( RT->SystemUser );
$reminder->Load($reminder_id);
( $ret, $msg ) = $reminder->SetQueue( $visible_queue->Id );
ok( $ret, "moved the reminder to the visible queue: $msg" );

my $reminder_as_replier = RT::Ticket->new( RT::CurrentUser->new($replier) );
$reminder_as_replier->Load($reminder_id);
ok( $reminder_as_replier->CurrentUserCanSee, 'the replier can see the reminder' );

my $popup = "/Helpers/CalendarEventInfo?event=ticket-$id";
$seer_m->get_ok( $popup, 'the seer can load the ticket popup' );
$seer_m->content_contains( $_, "the ticket popup shows the seer $_" )
    for 'hidden watchers', 'hidden-owner', 'hidden-requestor@example.com';

$m->get($popup);
is( $m->status, HTTP::Status::HTTP_FORBIDDEN, 'the ticket popup denies a replier without ShowTicket' );
$m->warning_like( qr/Permission Denied/, 'the ticket popup logged the denial' );
$m->content_lacks( $_, "the ticket popup does not disclose $_" )
    for 'hidden watchers', 'hidden-owner', @hidden_addresses;

# A reminder's popup shows the reminder's own columns, and only the subject
# of its ticket.
$popup = "/Helpers/CalendarEventInfo?event=reminder-$reminder_id";
$seer_m->get_ok( $popup, 'the seer can load the reminder popup' );
$seer_m->text_contains( 'visible reminder (hidden watchers)',
    'the reminder popup shows the seer the subject of its ticket' );

$m->get_ok( $popup, 'the replier can load the reminder popup' );
$m->text_contains( "visible reminder (#$id)",
    'the reminder popup identifies the ticket the replier cannot see by id' );
$m->content_lacks( $_, "the reminder popup does not disclose $_" )
    for 'hidden watchers', 'hidden-owner', @hidden_addresses;

done_testing();
