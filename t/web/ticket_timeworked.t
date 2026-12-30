use strict;
use warnings;
use RT::Test tests => undef, config => <<'CONFIG';
Set( $HideTimeFieldsFromUnprivilegedUsers, 1 );
Set( $DisplayTotalTimeWorked, 1 );
CONFIG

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

my $hidden_queue = RT::Test->load_or_create_queue( Name => 'Hidden time' );

my $unpriv = RT::Test->load_or_create_user(
    Name       => 'unpriv',
    Password   => 'password',
    Privileged => 0,
);
ok( !$unpriv->Privileged, 'test user is unprivileged' );

ok( RT::Test->add_rights(
        {   Principal => 'Requestor',
            Right     => [qw(ShowTicket SeeQueue ShowTicketComments)],
            Object    => $hidden_queue,
        }
    ),
    'granted rights to the Requestor role'
);

my $ticket = RT::Test->create_ticket(
    Queue         => $hidden_queue->id,
    Subject       => 'first',
    Requestor     => 'unpriv',
    TimeWorked    => 30,
    TimeEstimated => 100,
    TimeLeft      => 70,
);
ok( $ticket->SetTimeWorked(45), 'recorded more time worked' );

my $other = RT::Test->create_ticket(
    Queue      => $hidden_queue->id,
    Subject    => 'second',
    Requestor  => 'unpriv',
    TimeWorked => 5,
);

diag 'unprivileged user, spreadsheet export of ticket time fields';
{
    ok( $m->login( 'unpriv', 'password', logout => 1 ), 'logged in as the unprivileged user' );

    $m->get_ok( '/SelfService/Search/Results.tsv?Query=id=' . $ticket->id
            . '&Format=id,TimeWorked,TimeEstimated,TimeLeft,TotalTimeWorked' );
    my @rows = split /\n/, $m->content;
    is( $rows[1], join( "\t", $ticket->id, '', '', '', '' ), 'time columns are empty' );
}

diag 'unprivileged user, searching and sorting on hidden fields';
{
    for my $query ( 'TimeWorked > 40', 'TimeWorked > 50', 'TimeWorked < 1' ) {
        $m->get_ok( "/SelfService/Search/Results.tsv?Query=id>0 AND $query&Format=id" );
        my @ids = ( split /\n/, $m->content )[ 1 .. 2 ];
        is_deeply( \@ids, [ $ticket->id, $other->id ],
            "'$query' does not narrow the result set" );
    }

    my %order;
    for my $order (qw(ASC DESC)) {
        $m->get_ok( "/SelfService/Search/Results.tsv?Query=id>0&OrderBy=TimeWorked&Order=$order&Format=id" );
        $order{$order} = [ ( split /\n/, $m->content )[ 1 .. 2 ] ];
    }
    is_deeply( $order{ASC}, $order{DESC}, 'sorting on a hidden field has no effect' );
}

diag 'privileged users are unaffected';
{
    my $priv = RT::Test::Web->new;
    ok( $priv->login( 'root', 'password' ), 'logged in as root' );

    $priv->get_ok( '/Search/Results.tsv?Query=id=' . $ticket->id
            . '&Format=id,TimeWorked,TimeEstimated,TimeLeft' );
    my @rows = split /\n/, $priv->content;
    is( $rows[1], join( "\t", $ticket->id, '45 minutes', '1.67 hours (100 minutes)', '1.17 hours (70 minutes)' ),
        'time columns are exported in full' );

    $priv->get_ok( "/Search/Results.tsv?Query=Queue = 'Hidden time' AND TimeWorked > 40&Format=id" );
    my @ids = split /\n/, $priv->content;
    shift @ids;
    is_deeply( \@ids, [ $ticket->id ], 'searching on time worked still filters' );

    $priv->get_ok( '/Search/Results.tsv?Class=RT::Transactions&ObjectType=RT::Ticket'
            . '&Query=ObjectId=' . $ticket->id
            . '&Format=id,Field,OldValue,NewValue,TimeTaken' );
    $priv->content_contains( 'TimeWorked', 'the time change transaction is listed' );

    for my $predicate ( "TimeWorker = 'root'", "TimeWorkedDate < '2000-01-01'" ) {
        $priv->get_ok( '/Search/Results.tsv?Class=RT::Transactions&ObjectType=RT::Ticket'
                . '&Query=ObjectId=' . $ticket->Id . " AND $predicate&Format=id" );
        is( scalar( grep {/\S/} split /\n/, $priv->content ), 1, "searching on $predicate still filters" );
    }
}

diag 'reports and charts still render';
{
    my $priv = RT::Test::Web->new;
    ok( $priv->login( 'root', 'password' ), 'logged in as root' );

    $priv->get_ok( '/Search/Chart.html?Query=TimeWorked > 0&GroupBy=Status' );
    $priv->content_unlike( qr{System error|An internal RT error}, 'a ticket chart can filter on a time field' );

    $priv->get_ok( '/Search/Chart.html?Class=RT::Transactions&ObjectType=RT::Ticket'
            . '&Query=TimeTaken > 0&GroupBy=Creator&ChartFunction=SUM(TimeTaken)' );
    $priv->content_unlike( qr{System error|An internal RT error}, 'a transaction chart can total a time field' );
}

done_testing();
