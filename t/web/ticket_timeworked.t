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

    $m->goto_ticket($id);
    $m->follow_link_ok( { text => 'Links' }, "Followed link to Links" );

    ok( $m->form_with_fields("MemberOf-$id"), "found the form" );
    $m->field( "MemberOf-$id", "$child1_id $child2_id" );

    $m->submit;

    $m->content_like(
        qr{"DeleteLink-.*?ticket/$child1_id-MemberOf-"},
        "base for MemberOf: has child1 ticket",
    );
    $m->content_like(
        qr{"DeleteLink-.*?ticket/$child2_id-MemberOf-"},
        "base for MemberOf: has child2 ticket",
    );

    $m->goto_ticket($id);
    $m->content_like( qr{$child1_id:.*?\[new\]}, "has active ticket", );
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
        view => 'Modify',
        field => 'TimeWorked',
        form => 'TicketModify',
        title => "Modify ticket #$child1_id: child ticket 1",
        time => 45,
        user => 'user_a',
    }, {
        id => $child2_id,
        view => 'Modify',
        field => 'TimeWorked',
        form => 'TicketModify',
        title => "Modify ticket #$child2_id: child ticket 2",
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
        qr{(?s)Worked:.+?value">2\.83 hours \(170 minutes\)},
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
        qr{(?s)Worked:.+?value">45 minutes},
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
        qr{(?s)Worked:.+?value">2\.08 hours \(125 minutes\)},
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
