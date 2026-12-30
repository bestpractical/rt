
use strict;
use warnings;

use RT::Test tests => undef;
use RT::Ticket;
use RT::CustomField;
use HTTP::Request::Common;

my $queue_name = "CFSortQueue-$$";
my $queue = RT::Test->load_or_create_queue( Name => $queue_name );
ok($queue && $queue->id, "$queue_name - test queue creation");

diag "create multiple CFs: B, A and C";
my @cfs = ();
{
    my $cf = RT::CustomField->new( RT->SystemUser );
    my ($ret, $msg) = $cf->Create(
        Name  => "CF B",
        Queue => $queue->id,
        Type  => 'FreeformSingle',
    );
    ok($ret, "Custom Field Order created");
    push @cfs, $cf;
}
{
    my $cf = RT::CustomField->new( RT->SystemUser );
    my ($ret, $msg) = $cf->Create(
        Name  => "CF A",
        Queue => $queue->id,
        Type  => 'FreeformSingle',
    );
    ok($ret, "Custom Field Order created");
    push @cfs, $cf;
}
{
    my $cf = RT::CustomField->new( RT->SystemUser );
    my ($ret, $msg) = $cf->Create(
        Name  => "CF C",
        Queue => $queue->id,
        Type  => 'FreeformSingle',
    );
    ok($ret, "Custom Field Order created");
    push @cfs, $cf;
}

my ($baseurl, $m) = RT::Test->started_ok;
ok $m->login( root => 'password' ), 'logged in';

diag "reorder CFs: C, A and B";
{
    $m->get( '/Admin/Queues/' );
    $m->follow_link_ok( {text => $queue->id} );
    $m->follow_link_ok( {id  => 'page-settings-custom-fields-tickets'} );
    my @tmp = ($m->content =~ /(CF [ABC])/g);
    is_deeply(\@tmp, ['CF B', 'CF A', 'CF C']);

    $m->follow_link_ok( {text => '[Up]', n => 3} );
    $m->follow_link_ok( {text => '[Up]', n => 2} );
    $m->follow_link_ok( {text => '[Up]', n => 3} );

    @tmp = ($m->content =~ /(CF [ABC])/g);
    is_deeply(\@tmp, ['CF C', 'CF A', 'CF B']);
}

diag "check ticket create, display and edit pages";
{
    $m->get_ok( '/Ticket/Create.html?Queue=' . $queue->id, 'go to ticket create page with queue id' );

    my @tmp = ($m->content =~ /(CF [ABC])/g);
    is_deeply(\@tmp, ['CF C', 'CF A', 'CF B']);

    $m->submit_form(
        form_name => "TicketCreate",
        fields => { Subject => 'test' },
        button => 'SubmitTicket',
    );
    my ($tid) = ($m->content =~ /Ticket (\d+) created/i);
    ok $tid, "created a ticket successfully";

    @tmp = ($m->content =~ /(CF [ABC])/g);
    # Two groups here because inline-edit also adds corresponding labels
    is_deeply(\@tmp, ['CF C', 'CF A', 'CF B', 'CF C', 'CF A', 'CF B']);
    $m->follow_link_ok( {id => 'page-jumbo'});

    @tmp = ($m->content =~ /(CF [ABC])/g);
    is_deeply(\@tmp, ['CF C', 'CF A', 'CF B']);
}

diag "Reorder global custom fields";
{
    my @cfs = map {
        RT::Test->load_or_create_custom_field( Name => "CF $_", Type => 'FreeformSingle', Queue => 0 )
    } 1 .. 2;
    ok( $_->id, 'created a global ticket custom field' ) for @cfs;

    my $delegate = RT::Test->load_or_create_user( Name => 'delegate', Password => 'password' );
    ok( $delegate->id, 'created a user' );
    ok( $delegate->PrincipalObj->GrantRight( Right => 'ShowConfigTab', Object => RT->System ), 'granted ShowConfigTab' );
    ok( $delegate->PrincipalObj->GrantRight( Right => 'SeeCustomField', Object => RT->System ), 'granted SeeCustomField' );
    ok( !$delegate->HasRight( Right => 'AssignCustomFields', Object => RT->System ), 'no AssignCustomFields globally' );

    my $delegate_m = RT::Test::Web->new;
    ok( $delegate_m->login( 'delegate', 'password' ), 'logged in as the delegate' );

    my $page  = $baseurl . '/Admin/Global/CustomFields/Queue-Tickets.html';
    my @order = cf_order(@cfs);
    is( scalar @order, 2, 'both custom fields are applied globally' );

    $delegate_m->request( GET( $page . '?MoveCustomFieldDown=' . $cfs[0]->id, Referer => $page ) );
    $delegate_m->text_contains( '(No custom fields)', 'custom fields were not offered' );
    is_deeply( [ cf_order(@cfs) ], \@order, 'global custom field order is unchanged without AssignCustomFields' );

    ok( $delegate->PrincipalObj->GrantRight( Right => 'AssignCustomFields', Object => RT->System ),
        'granted AssignCustomFields globally' );
    $delegate_m->request( GET( $page . '?MoveCustomFieldDown=' . $order[0], Referer => $page ) );
    is_deeply( [ cf_order(@cfs) ], [ reverse @order ], 'global custom field order was changed with AssignCustomFields' );
}

sub cf_order {
    my %wanted  = map { $_->id => 1 } @_;
    my $records = RT::ObjectCustomFields->new( RT->SystemUser );
    $records->LimitToObjectId(0);
    return grep { $wanted{$_} } map { $_->CustomField } @{ $records->ItemsArrayRef };
}

done_testing;
