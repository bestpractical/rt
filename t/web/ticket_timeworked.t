use strict;
use warnings;
use RT::Test tests => undef, config => q{Set($DisplayTotalTimeWorked, 1); Set($TimeTrackingFirstDayOfWeek, 'Sunday');};

my ( $baseurl, $m ) = RT::Test->started_ok;
ok( $m->login, "Logged in" );

my $queue = RT::Test->load_or_create_queue( Name => 'General' );
ok( $queue->id, "loaded the General queue" );

my ( $child1, $child2 ) = RT::Test->create_tickets(
    { Queue   => 'General' },
    { Subject => 'child ticket 1', },
    { Subject => 'child ticket 2', },
);

my ( $child1_id, $child2_id ) = ( $child1->id, $child2->id );
my $parent_id; # id of the parent ticket

diag "add ticket links for timeworked tests"; {
    my $ticket = RT::Test->create_ticket(
        Queue   => 'General',
        Subject => "timeworked parent",
    );
    my $id = $parent_id = $ticket->id;

    # Make child1 and child2 children of the parent. The row-based Links editor is JS-driven,
    # so link via the API.
    for my $child_id ( $child1_id, $child2_id ) {
        my ( $ok, $msg ) = $ticket->AddLink( Type => 'MemberOf', Base => $child_id );
        ok $ok, "linked child #$child_id under the parent: $msg";
    }

    $m->goto_ticket($id);
    $m->content_like( qr{Display\.html\?id=$child1_id\b}, "parent links to child1" );
    $m->content_like( qr{Display\.html\?id=$child2_id\b}, "parent links to child2" );
}

diag "adding timeworked values for child tickets"; {
    my $user_a = RT::Test->load_or_create_user(
        Name => 'user_a', Password => 'password',
    );
    ok $user_a && $user_a->id, 'loaded or created user';

    my $user_b = RT::Test->load_or_create_user(
        Name => 'user_b', Password => 'password',
    );
    ok $user_b && $user_b->id, 'loaded or created user';

    ok( RT::Test->set_rights(
        { Principal => $user_a, Right => [qw(SeeQueue ShowTicket ModifyTicket CommentOnTicket)] },
        { Principal => $user_b, Right => [qw(SeeQueue ShowTicket ModifyTicket CommentOnTicket)] },
    ), 'set rights');


    my @updates = ({
        id => $child1_id,
        view => 'ModifyAll',
        field => 'TimeWorked',
        form => 'TicketModifyAll',
        title => "Ticket #$child1_id Jumbo update: child ticket 1",
        time => 45,
        user => 'user_a',
    }, {
        id => $child2_id,
        view => 'ModifyAll',
        field => 'TimeWorked',
        form => 'TicketModifyAll',
        title => "Ticket #$child2_id Jumbo update: child ticket 2",
        time => 35,
        user => 'user_a',
    }, {
        id => $child2_id,
        view => 'Update',
        field => 'UpdateTimeWorked',
        form => 'TicketUpdate',
        title => "Update ticket #$child2_id: child ticket 2",
        time => 90,
        user => 'user_b',
    });

    foreach my $update ( @updates ) {
        my $agent = RT::Test::Web->new;
        ok $agent->login($update->{user}, 'password'), 'logged in as user';
        $agent->goto_ticket( $update->{id}, $update->{view} );
        $agent->title_is( $update->{title}, 'have child ticket page' );
        ok( $agent->form_name( $update->{form} ), 'found the form' );
        $agent->field( $update->{field}, $update->{time} );
        $agent->submit_form( button => 'SubmitTicket' );
    }
}

diag "checking parent ticket for expected timeworked data"; {
    $m->goto_ticket( $parent_id );
    $m->title_is( "#$parent_id: timeworked parent");
    $m->content_like(
        qr{(?s)value">2\.83 hours \(170 minutes\)},
        "found expected total TimeWorked in parent ticket"
    );
    $m->content_like(
        qr{(?s)user_a:.+?value">1\.33 hours \(80 minutes\)},
        "found expected user_a TimeWorked in parent ticket"
    );
    $m->content_like(
        qr{(?s)user_b:.+?value">1\.5 hours \(90 minutes\)},
        "found expected user_b TimeWorked in parent ticket"
    );
}

diag "checking child ticket 1 for expected timeworked data"; {
    $m->goto_ticket( $child1_id );
    $m->title_is( "#$child1_id: child ticket 1");
    $m->content_like(
        qr{(?s)value">45 minutes},
        "found expected total TimeWorked in child ticket 1"
    );
    $m->content_like(
        qr{(?s)user_a:.+?value">45 minutes},
        "found expected user_a TimeWorked in child ticket 1"
    );
}

diag "checking child ticket 2 for expected timeworked data"; {
    $m->goto_ticket( $child2_id );
    $m->title_is( "#$child2_id: child ticket 2");
    $m->content_like(
        qr{(?s)value">2\.08 hours \(125 minutes\)},
        "found expected total TimeWorked in child ticket 2"
    );
    $m->content_like(
        qr{(?s)user_a:.+?value">35 minutes},
        "found expected user_a TimeWorked in child ticket 2"
    );
    $m->content_like(
        qr{(?s)user_b:.+?value">1\.5 hours \(90 minutes\)},
        "found expected user_b TimeWorked in child ticket 2"
    );
}

diag "TimeWorkedReport queue filter works for both queue id and name";
{
    my $other_queue = RT::Test->load_or_create_queue( Name => 'Other' );
    ok $other_queue && $other_queue->id, 'loaded or created Other queue';

    my $other_ticket = RT::Test->create_ticket(
        Queue => $other_queue->id, Subject => 'worked ticket in Other', TimeWorked => 20,
    );
    ok $other_ticket->id, 'created ticket with time worked in Other queue';
    my $other_tid = $other_ticket->id;

    my $root = RT::User->new( RT->SystemUser );
    $root->Load('root');

    my $report_url = "$baseurl/Reports/TimeWorkedReport.html";
    my $start_date = '2020-01-01';
    my $end_date   = '2035-12-31';

    my $run_report = sub {
        my $queue_value = shift;
        $m->get_ok( $report_url, 'fetched TimeWorkedReport form' );
        ok( $m->form_with_fields(qw(StartDate EndDate Queue)), 'found report form' );
        $m->set_fields(
            StartDate => $start_date,
            EndDate   => $end_date,
            Queue     => $queue_value,
        );
        $m->click_button( value => 'See Time' );
    };

    diag 'Queue filter by id (default drop-down)';
    $run_report->( $queue->id );
    $m->content_like( qr{/Ticket/Display\.html\?id=\Q$child1_id\E"},
        'report by queue id includes a General ticket' );
    $m->content_unlike( qr{/Ticket/Display\.html\?id=\Q$other_tid\E"},
        'report by queue id excludes the Other-queue ticket' );
    $m->content_unlike( qr/No tickets found/, 'report by queue id is not empty' );

    diag 'Queue filter by name (AutocompleteQueues preference enabled)';
    $root->SetPreferences( $RT::System =>
            { %{ $root->Preferences($RT::System) || {} }, AutocompleteQueues => 1 } );

    $m->get_ok( $report_url, 'fetched TimeWorkedReport form with autocomplete' );
    ok( $m->form_with_fields(qw(StartDate EndDate Queue)), 'found report form' );
    is( $m->current_form->find_input('Queue')->type, 'text',
        'Queue field is a text input when AutocompleteQueues is enabled' );

    $run_report->( $queue->Name );
    $m->content_like( qr{/Ticket/Display\.html\?id=\Q$child1_id\E"},
        'report by queue name includes a General ticket' );
    $m->content_unlike( qr{/Ticket/Display\.html\?id=\Q$other_tid\E"},
        'report by queue name excludes the Other-queue ticket' );
    $m->content_unlike( qr/No tickets found/, 'report by queue name is not empty' );

    # Restore the default so later additions to this file are unaffected.
    $root->SetPreferences( $RT::System =>
            { %{ $root->Preferences($RT::System) || {} }, AutocompleteQueues => 0 } );
}

my ( %tz_user, %tz_mech );
for my $tz ( 'Europe/Paris', 'America/Santiago' ) {
    $tz_user{$tz} = RT::Test->load_or_create_user( Name => $tz, Password => 'password', Timezone => $tz );
    ok( RT::Test->add_rights( { Principal => $tz_user{$tz}, Right => 'SuperUser' } ), "Granted SuperUser to $tz user" );
    $tz_mech{$tz} = RT::Test::Web->new;
    ok( $tz_mech{$tz}->login( $tz, 'password' ), "Logged in as $tz user" );
}

sub ticket_worked_on {
    my $tz     = shift;
    my $date   = shift;
    my $ticket = RT::Test->create_ticket( Queue => 'General', Subject => "Worked on $date" );
    my ( $ret, $msg ) = $ticket->Comment(
        Content        => 'Work',
        TimeTaken      => 30,
        TimeWorker     => $tz_user{$tz}->Id,
        TimeWorkedDate => $date,
    );
    ok( $ret, "Worked on ticket " . $ticket->Id . " on $date" );
    return $ticket->Id;
}

sub found_ticket {
    my $mech = shift;
    my $id   = shift;
    return $mech->find_link( url_regex => qr{/Ticket/Display\.html\?id=$id$} ) ? 1 : 0;
}

sub first_day {
    my $mech = shift;
    my @days = $mech->content =~ m{<h5[^>]*>([^<]+)</h5>}g;
    return $days[0];
}

diag "Dates entered on a day that has no midnight";
{
    my $before = ticket_worked_on( 'America/Santiago', '2023-09-02' );
    my $on     = ticket_worked_on( 'America/Santiago', '2023-09-03' );

    my $mech = $tz_mech{'America/Santiago'};
    $mech->get_ok("$baseurl/Tools/MyWeek.html?Date=2023-09-03");
    is( first_day($mech), 'Sun, 03 Sep 2023', 'My Week starts on the entered date' );
    ok( found_ticket( $mech, $on ), 'My Week shows ticket worked on the entered date' );

    $mech->get_ok("$baseurl/Reports/TimeSearch.html?Query=id>0&StartDate=2023-09-03&EndDate=2023-09-03&DoSearch=1");
    ok( !found_ticket( $mech, $before ), 'No ticket worked on the day before the entered dates' );
    ok( found_ticket( $mech, $on ),      'Found ticket worked on the entered dates' );

    $mech->get_ok("$baseurl/Reports/TimeWorkedReport.html?StartDate=2023-09-03&EndDate=2023-09-03");
    ok( !found_ticket( $mech, $before ), 'No ticket worked on the day before in the report' );
    ok( found_ticket( $mech, $on ),      'Found ticket worked on the entered dates in the report' );
}

diag "My Week for users ahead of UTC";
{
    my $first = ticket_worked_on( 'Europe/Paris', '2027-01-03' );
    my $last  = ticket_worked_on( 'Europe/Paris', '2027-01-09' );
    my $next  = ticket_worked_on( 'Europe/Paris', '2027-01-10' );

    my $mech = $tz_mech{'Europe/Paris'};
    $mech->get_ok("$baseurl/Tools/MyWeek.html?Date=2027-01-05");
    is( first_day($mech), 'Sun, 03 Jan 2027', 'My Week starts on Sunday' );
    ok( found_ticket( $mech, $first ), 'Found ticket worked on the first day of the week' );
    ok( found_ticket( $mech, $last ),  'Found ticket worked on the last day of the week' );
    ok( !found_ticket( $mech, $next ), 'No ticket worked on the first day of next week' );
}

done_testing();
