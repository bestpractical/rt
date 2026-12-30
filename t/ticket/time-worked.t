use strict;
use warnings;

use RT::Test tests => undef;

my $queue = RT::Test->load_or_create_queue( Name => 'General' );
ok $queue && $queue->id, "loaded or created a queue";
my $root = RT::User->new(RT->SystemUser);
$root->Load('root');
ok($root->Id, "Loaded " . $root->Name . " user");

my $test_user = RT::Test->load_or_create_user( Name => 'worker', EmailAddress => 'worker@example.com', Password => 'password' );

my $date = RT::Date->new(RT->SystemUser);
$date->Set(Format => 'ISO', Value => '2024-08-01 15:10:00');
is($date->ISO, '2024-08-01 15:10:00', "Test date set");
my $test_date = $date->Date( Timezone => 'user' );
ok( $test_date, "Test day is $test_date" );

my $now = RT::Date->new(RT->SystemUser);
$date->SetToNow;
my $current_date = $date->Date( Timezone => 'user' );
ok( $current_date, "Current day is $current_date" );

diag 'set on Create';
{
    my $ticket = RT::Test->create_ticket(
        Queue => $queue->id, TimeWorked => 10,
    );
    is $ticket->TimeWorked, 10, 'correct value';

    my $txn = RT::Transaction->new( RT->SystemUser );
    $txn->LoadByCols(
        ObjectType => 'RT::Ticket', ObjectId => $ticket->id,
        Type => 'Create',
    );
    ok $txn->id, 'found transaction';
    is $txn->TimeTaken, 10, 'correct value';
    is( $txn->Creator, 1, 'Created by RT_System' );
    is( $txn->TimeWorker, RT->SystemUser->Id, 'Correct worker');
    is( $txn->TimeWorkedDate, $current_date, 'Worked date set');
}

diag 'Set on Create with worker and worked date';
{
    my $ticket = RT::Test->create_ticket(
        Queue => $queue->id, TimeWorked => 10, TimeWorker => $test_user->Id, TimeWorkedDate => $test_date
    );
    is $ticket->TimeWorked, 10, 'correct value';

    my $txn = RT::Transaction->new( RT->SystemUser );
    $txn->LoadByCols(
        ObjectType => 'RT::Ticket', ObjectId => $ticket->id,
        Type => 'Create',
    );
    ok $txn->id, 'found transaction';
    is $txn->TimeTaken, 10, 'correct value';
    is( $txn->Creator, 1, 'Created by RT_System' );
    is( $txn->TimeWorker, $test_user->Id, 'Correct worker set ' . $test_user->Id );
    is( $txn->TimeWorkedDate, $test_date, "Correct worked date set $test_date" );
}

diag 'set on Comment';
{
    my $ticket = RT::Test->create_ticket( Queue => $queue->id );
    ok !$ticket->TimeWorked, 'correct value';
    $ticket->Comment( Content => 'test', TimeTaken => 10 );
    is $ticket->TimeWorked, 10, 'correct value';

    my $txn = RT::Transaction->new( RT->SystemUser );
    $txn->LoadByCols(
        ObjectType => 'RT::Ticket', ObjectId => $ticket->id,
        Type => 'Comment',
    );
    ok $txn->id, 'found transaction';
    is $txn->TimeTaken, 10, 'correct value';
    is( $txn->Creator, 1, 'Created by RT_System' );
    is( $txn->TimeWorker, RT->SystemUser->Id, 'Correct worker');
    is( $txn->TimeWorkedDate, $current_date, 'Worked date set');
}

diag 'Set on Comment with worker and worked date';
{
    my $ticket = RT::Test->create_ticket( Queue => $queue->id );
    ok !$ticket->TimeWorked, 'correct value';
    $ticket->Comment( Content => 'test', TimeTaken => 10, TimeWorker => $test_user->Id, TimeWorkedDate => $test_date );
    is $ticket->TimeWorked, 10, 'correct value';

    my $txn = RT::Transaction->new( RT->SystemUser );
    $txn->LoadByCols(
        ObjectType => 'RT::Ticket', ObjectId => $ticket->id,
        Type => 'Comment',
    );
    ok $txn->id, 'found transaction';
    is $txn->TimeTaken, 10, 'correct value';
    is( $txn->Creator, 1, 'Created by RT_System' );
    is( $txn->TimeWorker, $test_user->Id, 'Correct worker set ' . $test_user->Id );
    is( $txn->TimeWorkedDate, $test_date, "Correct worked date set $test_date" );
}

diag 'update';
{
    my $ticket = RT::Test->create_ticket( Queue => $queue->id );
    ok !$ticket->TimeWorked, 'correct value';
    $ticket->SetTimeWorked( 10 );
    is $ticket->TimeWorked, 10, 'correct value';

    my $txn = RT::Transaction->new( RT->SystemUser );
    $txn->LoadByCols(
        ObjectType => 'RT::Ticket', ObjectId => $ticket->id,
        Type => 'Set', Field => 'TimeWorked',
    );
    ok $txn->id, 'found transaction';
    is $txn->TimeTaken, 10, 'correct value';
    is( $txn->Creator, 1, 'Created by RT_System' );
    is( $txn->TimeWorker, RT->SystemUser->Id, 'Correct worker');
    is( $txn->TimeWorkedDate, $current_date, 'Worked date set');
}

diag 'Update with worker and worked date';
{
    my $ticket = RT::Test->create_ticket( Queue => $queue->id );
    ok !$ticket->TimeWorked, 'correct value';
    $ticket->SetTimeWorked( 10, $test_user->Id, $test_date );
    is $ticket->TimeWorked, 10, 'correct value';

    my $txn = RT::Transaction->new( RT->SystemUser );
    $txn->LoadByCols(
        ObjectType => 'RT::Ticket', ObjectId => $ticket->id,
        Type => 'Set', Field => 'TimeWorked',
    );
    ok $txn->id, 'found transaction';
    is $txn->TimeTaken, 10, 'correct value';
    is( $txn->Creator, 1, 'Created by RT_System' );
    is( $txn->TimeWorker, $test_user->Id, 'Correct worker set ' . $test_user->Id );
    is( $txn->TimeWorkedDate, $test_date, "Correct worked date set $test_date" );
}

diag 'on Merge';
{
    my $ticket = RT::Test->create_ticket(
        Queue => $queue->id, TimeWorked => 7,
    );
    {
        my $tmp = RT::Test->create_ticket(
            Queue => $queue->id, TimeWorked => 13,
        );
        my ($status, $msg) = $tmp->MergeInto( $ticket->id );
        ok $status, "merged tickets";
    }
    $ticket->Load( $ticket->id );
    is $ticket->TimeWorked, 20, 'correct value';
}

RT->Config->Set( HideTimeFieldsFromUnprivilegedUsers => 1 );

my $unpriv = RT::Test->load_or_create_user( Name => 'unpriv', Privileged => 0 );
ok( !$unpriv->Privileged, 'test user is unprivileged' );

ok( RT::Test->add_rights( { Principal => 'Requestor', Right => [qw(ShowTicket SeeQueue)], Object => $queue } ),
    'granted rights to the Requestor role' );

my $ticket = RT::Test->create_ticket(
    Queue         => $queue->id,
    Requestor     => 'unpriv',
    TimeWorked    => 30,
    TimeEstimated => 100,
    TimeLeft      => 70,
);
ok( $ticket->SetTimeWorked(45), 'recorded more time worked' );

diag 'the system user sees complete data';
{
    my $sys = RT::Ticket->new( RT->SystemUser );
    $sys->Load( $ticket->id );
    ok( $sys->CurrentUserCanSeeTime, 'the system user can see time fields' );

    my %store = $sys->Serialize;
    is( $store{TimeWorked},    45,  'TimeWorked survives serialization' );
    is( $store{TimeEstimated}, 100, 'TimeEstimated survives serialization' );
    is( $store{TimeLeft},      70,  'TimeLeft survives serialization' );

    my $txns = RT::Transactions->new( RT->SystemUser );
    $txns->Limit( FIELD => 'ObjectId', VALUE => $ticket->id );
    $txns->Limit( FIELD => 'ObjectType', VALUE => 'RT::Ticket' );
    $txns->Limit( FIELD => 'Field', VALUE => 'TimeWorked' );
    my $txn = $txns->First;
    ok( $txn && $txn->id, 'the time change transaction is visible to the system user' );
    is( $txn->NewValue, 45, 'and carries its values' );
}

diag 'time fields are hidden from the unprivileged user, including in Serialize';
{
    my $current_user = RT::CurrentUser->new;
    $current_user->Load( $unpriv->id );

    my $as_unpriv = RT::Ticket->new($current_user);
    $as_unpriv->Load( $ticket->id );
    ok( !$as_unpriv->CurrentUserCanSeeTime, 'the unprivileged user may not see time fields' );

    is( $as_unpriv->TimeWorked,      undef, 'the accessor hides time worked' );
    is( $as_unpriv->TimeWorkedAsString, '', 'and renders as empty' );
    is( $as_unpriv->TotalTimeWorked, 0,     'total time worked is zero rather than a partial sum' );
    is_deeply( $as_unpriv->TimeWorkedPerUser,      {}, 'no per user time, which would name the workers' );
    is_deeply( $as_unpriv->TotalTimeWorkedPerUser, {}, 'nor per user time across children' );

    my %store = $as_unpriv->Serialize;
    ok( !exists $store{$_}, "$_ is not serialized" ) for qw(TimeWorked TimeEstimated TimeLeft);

    my $txns = $ticket->Transactions;
    $txns->Limit( FIELD => 'Field', VALUE => 'TimeWorked' );
    ok( $txns->First->id, 'found the time change transaction as a privileged search' );

    my $txn = RT::Transaction->new($current_user);
    $txn->Load( $txns->First->id );
    ok( !$txn->CurrentUserCanSee, 'the time change transaction is not visible at all' );
    is( $txn->NewValue,  undef, 'so the accessor hides the new value' );
    is( $txn->TimeTaken, undef, 'and the time taken' );

    %store = $txn->Serialize;
    ok( !exists $store{TimeTaken}, 'TimeTaken is not serialized' );

    $txn = RT::Transaction->new($current_user);
    $txn->Load( $ticket->Transactions->First->id );
    ok( $txn->CurrentUserCanSee, 'the create transaction is visible' );
    is( $txn->TimeTaken, undef, 'but its time taken is hidden' );
}

sub dump_txns {
    my $ticket = shift;
    my $txns = $ticket->Transactions;
    while ( my $txn = $txns->Next ) {
        diag sprintf "#%d\t%s\t%s\t%d", map $txn->$_() // '', qw(id Type Field TimeTaken);
    }
}

done_testing;
