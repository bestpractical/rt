use strict;
use warnings;

use RT::Test tests => undef;

my ( $baseurl, $m ) = RT::Test->started_ok;
ok $m->login, 'logged in as root';
my $root = RT::User->new(RT->SystemUser);
ok( $root->Load('root'), 'load root user' );

my $queue_name = 'test queue';

my $queue_id;
diag "Create a queue";
{
    $m->follow_link( id => 'admin-queues-create');

    # Test queue form validation
    $m->submit_form(
        form_name => 'ModifyQueue',
        fields => {
            Name => '',
        },
        button => 'Submit',
    );
    $m->text_contains('Queue name is required');
    $m->submit_form(
        form_name => 'ModifyQueue',
        fields => {
            Name => '0',
        },
        button => 'Submit',
    );
    $m->text_contains("'0' is not a valid name");
    $m->submit_form(
        form_name => 'ModifyQueue',
        fields => {
            Name => '1',
        },
        button => 'Submit',
    );
    $m->text_contains("'1' is not a valid name");
    $m->submit_form(
        form_name => 'ModifyQueue',
        fields => {
            Name => $queue_name,
        },
        button => 'Submit',
    );
    $m->content_contains('Queue created', 'created queue sucessfully' );
    $m->text_lacks('PageLayoutMapping update', 'no mapping update messages on create');
    my $config = RT::Configuration->new( RT->SystemUser );
    $config->LoadByCols( Name => 'PageLayoutMapping', Disabled => 0 );
    ok( !$config->Id, 'PageLayoutMapping is not updated' );

    # Test validation on update
    $m->form_name('ModifyQueue');
    $m->set_fields(
        Name => '',
    );
    $m->click_button(value => 'Save Changes');
    $m->content_contains('Illegal value for Name');

    $m->form_name('ModifyQueue');
    $m->set_fields(
        Name => '0',
    );
    $m->click_button(value => 'Save Changes');
    $m->content_contains('Illegal value for Name');

    $m->form_name('ModifyQueue');
    $m->set_fields(
        Name => '1',
    );
    $m->click_button(value => 'Save Changes');
    $m->content_contains('Illegal value for Name');

    $queue_id = $m->form_name('ModifyQueue')->value('id');
    ok $queue_id, "found id of the queue in the form, it's #$queue_id";

    $m->follow_link( id => 'admin-queues-create' );
    $m->submit_form(
        form_name => 'ModifyQueue',
        fields    => {
            Name            => $queue_name . ' 2',
            'Layout-Create' => 'One Column',
        },
        button => 'Submit',
    );
    $m->content_contains( 'Queue created', 'created queue sucessfully' );
    $m->text_lacks( 'PageLayoutMapping update', 'no mapping update messages on create' );
    $config = RT::Configuration->new( RT->SystemUser );
    $config->LoadByCols( Name => 'PageLayoutMapping', Disabled => 0 );
    ok( $config->Id, 'PageLayoutMapping is updated' );
    is( $config->DecodedContent->{'RT::Ticket'}{Create}[0]{Layout}{"$queue_name 2"},
        'One Column', 'PageLayoutMapping content' );
}

diag 'the queue page changes nothing without its submit button';
{
    my $queue = RT::Test->load_or_create_queue( Name => 'submit test queue' );
    my $queue_cf = RT::Test->load_or_create_custom_field( Name => 'queue cf', Type => 'FreeformSingle', LookupType => 'RT::Queue' );
    ok( ( $queue_cf->AddToObject($queue) )[0], 'applied queue cf' );

    my $cf_arg = 'Object-RT::Queue-' . $queue->id . '-CustomField-' . $queue_cf->id . '-Value';
    $m->get_ok( '/Admin/Queues/Modify.html?id=' . $queue->id . "&Lifecycle=approvals&Description=changed&$cf_arg=changed&$cf_arg-Magic=1" );
    $queue->Load( $queue->id );
    is( $queue->Lifecycle, 'default', 'lifecycle not changed' );
    is_empty( $queue->Description, 'description not changed' );
    is( $queue->FirstCustomFieldValue( $queue_cf->id ), undef, 'custom field not changed' );

    $m->get_ok('/Admin/Queues/Modify.html?id=new&Name=no-submit-queue');
    my $new_queue = RT::Queue->new( RT->SystemUser );
    $new_queue->Load('no-submit-queue');
    ok( !$new_queue->id, 'queue not created' );

    $m->get_ok( '/Admin/Queues/Modify.html?id=' . $queue->id );
    $m->submit_form_ok(
        {   form_name => 'ModifyQueue',
            fields    => { Lifecycle => 'approvals', Description => 'changed', $cf_arg => 'changed' },
            button    => 'Submit',
        },
        'submitted the queue form'
    );
    $queue->Load( $queue->id );
    is( $queue->Lifecycle,   'approvals', 'lifecycle changed on submit' );
    is( $queue->Description, 'changed',   'description changed on submit' );
    is( $queue->FirstCustomFieldValue( $queue_cf->id ), 'changed', 'custom field changed on submit' );
}

done_testing;
