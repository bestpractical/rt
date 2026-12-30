
use strict;
use warnings;
use RT;
use RT::Test tests => undef;


{

ok (require RT::Action::CreateTickets);
use_ok('RT::Scrip');
use_ok('RT::Template');
use_ok('RT::ScripAction');
use_ok('RT::ScripCondition');
use_ok('RT::Ticket');

use_ok('RT::CustomField');

my $global_cf = RT::CustomField->new($RT::SystemUser);
my ($id, $msg)=  $global_cf->Create( Name => 'GlobalCF',
                                 Queue => '0',
                                 SortOrder => '1',
                                 Description => 'A Testing custom field',
                                 Type=> 'SelectSingle');
ok($id, 'Global custom field correctly created');

($id,$msg) = $global_cf->AddValue(Name => 'A Value');
ok($id,$msg);

my $approvalsq = RT::Queue->new(RT->SystemUser);
$approvalsq->Create(Name => 'Approvals');
ok ($approvalsq->Id, "Created Approvals test queue");

my $queue_cf = RT::CustomField->new($RT::SystemUser);
($id) = $queue_cf->Create(
    Name => 'QueueCF',
    Queue => $approvalsq->Id,
    SortOrder => 2,
    Description => 'A testing queue-specific custom field',
    Type => 'SelectSingle',
);
ok($id, 'Queue-specific custom field correctly created');

($id,$msg) = $queue_cf->AddValue(Name => 'Another Value');
ok($id,$msg);

my $queue_cr = RT::CustomRole->new($RT::SystemUser);
($id) = $queue_cr->Create(
    Name => 'QueueCR',
    Description => 'Test queue CustomRole'
);
ok($id, 'Queue custom role successfully created');

# Add the custom role to the Approvals queue
($id, $msg) = $queue_cr->AddToObject($approvalsq->Id);
ok($id, "Added custom role to Approvals queue: $msg");

my $approvals = 
'===Create-Ticket: approval
Queue: Approvals
Type: approval
AdminCc: root@localhost
AdminCc: admin@example.com
Depended-On-By: {$Tickets{"TOP"}->Id}
Refers-To: TOP 
CustomField-GlobalCF: A Value
CustomField-QueueCF: Another Value
CustomRole-QueueCR: root@localhost
CustomRole-QueueCR: admin@example.com
Subject: Approval for ticket: {$Tickets{"TOP"}->Id} - {$Tickets{"TOP"}->Subject}
Due: {time + 86400}
Content-Type: text/plain
Content: Your approval is requested for the ticket {$Tickets{"TOP"}->Id}: {$Tickets{"TOP"}->Subject}
Blah
Blah
ENDOFCONTENT
===Create-Ticket: two
Subject: Manager approval.
Depended-On-By: approval
Queue: Approvals
Content-Type: text/plain
Content: 
Your minion approved ticket {$Tickets{"TOP"}->Id}. you ok with that?
ENDOFCONTENT
';

like ($approvals , qr/Content/, "Read in the approvals template");

my $apptemp = RT::Template->new(RT->SystemUser);
$apptemp->Create( Content => $approvals, Name => "Approvals", Queue => "0");

ok ($apptemp->Id);

my $q = RT::Queue->new(RT->SystemUser);
$q->Create(Name => 'WorkflowTest');
ok ($q->Id, "Created workflow test queue");

my $scrip = RT::Scrip->new(RT->SystemUser);
my ($sval, $smsg) =$scrip->Create( ScripCondition => 'On Transaction',
                ScripAction => 'Create Tickets',
                Template => 'Approvals',
                Queue => $q->Id);
ok ($sval, $smsg);
ok ($scrip->Id, "Created the scrip");
ok ($scrip->TemplateObj->Id, "Created the scrip template");
ok ($scrip->ConditionObj->Id, "Created the scrip condition");
ok ($scrip->ActionObj->Id, "Created the scrip action");

my $t = RT::Ticket->new(RT->SystemUser);
my($tid, $ttrans, $tmsg) = $t->Create(Subject => "Sample workflow test",
           Owner => "root",
           Queue => $q->Id);

ok ($tid,$tmsg);

my $deps = $t->DependsOn;
is ($deps->Count, 1, "The ticket we created depends on one other ticket");
my $dependson= $deps->First->TargetObj;
ok ($dependson->Id, "It depends on a real ticket");
is ($dependson->FirstCustomFieldValue('GlobalCF'), 'A Value',
  'global custom field was set');
is ($dependson->FirstCustomFieldValue('QueueCF'), 'Another Value',
  'queue custom field was set');

# Test that AdminCc is working
my $admincc_addresses = $dependson->AdminCcAddresses;
is($admincc_addresses, 'admin@example.com, root@localhost', "AdminCc was set");

# Test that custom role was set correctly
my $custom_role_addresses = $dependson->RoleAddresses($queue_cr->GroupType);
is($custom_role_addresses, 'admin@example.com, root@localhost', "Custom role was set");

unlike ($dependson->Subject, qr/\{/, "The subject doesn't have braces in it. that means we're interpreting expressions");
is ($t->ReferredToBy->Count,1, "It's only referred to by one other ticket");
is ($t->ReferredToBy->First->BaseObj->Id,$t->DependsOn->First->TargetObj->Id, "The same ticket that depends on it refers to it.");

# Test Update-Ticket functionality with custom roles
diag("Testing Update-Ticket functionality");

# Create a simple ticket to update
my $update_ticket = RT::Test->create_ticket(
    Queue     => $approvalsq,
    Subject   => 'Test ticket for updating',
    AdminCc   => 'staff1@example.com',
    Requestor => 'original-requestor@example.com'
);
ok($update_ticket->Id, "Created test ticket to update");

# Verify initial state
is($update_ticket->AdminCcAddresses, 'staff1@example.com', 'AdminCc is set');
is($update_ticket->RequestorAddresses, 'original-requestor@example.com', 'Requestor is set');
is($update_ticket->RoleAddresses($queue_cr->GroupType), '', 'Initially no custom role members');

# Create an update template with custom roles and same requestor (duplicate test)
my $update_template_content = <<"EOF";
===Update-Ticket: ${\$update_ticket->Id}
Subject: Updated ticket subject
AdminCc: update-admin\@example.com
Requestor: original-requestor\@example.com
CustomRole-QueueCR: update-customrole\@example.com
Content: This ticket has been updated
ENDOFCONTENT
EOF

my $update_template = RT::Template->new(RT->SystemUser);
my ($template_id, $template_msg) = $update_template->Create(
    Content => $update_template_content,
    Name    => "UpdateTest",
    Queue   => "0"
);
ok($template_id, "Created update template: $template_msg");

# Create a scrip to test the update functionality
my $update_scrip = RT::Scrip->new(RT->SystemUser);
my ($scrip_id, $scrip_msg) = $update_scrip->Create(
    ScripCondition => 'On Comment',
    ScripAction    => 'Create Tickets',
    Template       => 'UpdateTest',
    Queue          => $update_ticket->QueueObj->Id
);
ok($scrip_id, "Created update scrip: $scrip_msg");

# Trigger the scrip by commenting on the ticket
my ($comment_id, $comment_msg) = $update_ticket->Comment(
    Content => 'Triggering update scrip'
);
ok($comment_id, "Added comment to trigger scrip: $comment_msg");

# Check that the ticket was updated
$update_ticket->Load($update_ticket->Id); # Reload to get updated data
is($update_ticket->Subject, 'Updated ticket subject', 'Subject was updated');
is($update_ticket->AdminCcAddresses, 'update-admin@example.com', 'AdminCc was added via update');
is($update_ticket->RoleAddresses($queue_cr->GroupType), 'update-customrole@example.com', 'Custom role was added via update');

# Test for duplicate prevention - the Requestor should not be duplicated
my $final_requestor = $update_ticket->RequestorAddresses;
is($final_requestor, 'original-requestor@example.com', 'Requestor should not be duplicated (only one copy)');

use RT::Action::CreateTickets;
my $action =  RT::Action::CreateTickets->new( CurrentUser => RT->SystemUser);

# comma-delimited templates
my $commas = <<"EOF";
id,Queue,Subject,Owner,Content
ticket1,General,"foo, bar",root,blah
ticket2,General,foo bar,root,blah
ticket3,General,foo' bar,root,blah'boo
ticket4,General,foo' bar,,blah'boo
EOF


# Comma delimited templates with missing data
my $sparse_commas = <<"EOF";
id,Queue,Subject,Owner,Requestor
ticket14,General,,,bobby
ticket15,General,,,tommy
ticket16,General,,suzie,tommy
ticket17,General,Foo "bar" baz,suzie,tommy
ticket18,General,'Foo "bar" baz',suzie,tommy
ticket19,General,'Foo bar' baz,suzie,tommy
EOF


# tab-delimited templates
my $tabs = <<"EOF";
id\tQueue\tSubject\tOwner\tContent
ticket10\tGeneral\t"foo' bar"\troot\tblah'
ticket11\tGeneral\tfoo, bar\troot\tblah
ticket12\tGeneral\tfoo' bar\troot\tblah'boo
ticket13\tGeneral\tfoo' bar\t\tblah'boo
EOF

my %expected;

$expected{ticket1} = <<EOF;
Queue: General
Subject: foo, bar
Owner: root
Content: blah
ENDOFCONTENT
EOF

$expected{ticket2} = <<EOF;
Queue: General
Subject: foo bar
Owner: root
Content: blah
ENDOFCONTENT
EOF

$expected{ticket3} = <<EOF;
Queue: General
Subject: foo' bar
Owner: root
Content: blah'boo
ENDOFCONTENT
EOF

$expected{ticket4} = <<EOF;
Queue: General
Subject: foo' bar
Owner: 
Content: blah'boo
ENDOFCONTENT
EOF

$expected{ticket10} = <<EOF;
Queue: General
Subject: foo' bar
Owner: root
Content: blah'
ENDOFCONTENT
EOF

$expected{ticket11} = <<EOF;
Queue: General
Subject: foo, bar
Owner: root
Content: blah
ENDOFCONTENT
EOF

$expected{ticket12} = <<EOF;
Queue: General
Subject: foo' bar
Owner: root
Content: blah'boo
ENDOFCONTENT
EOF

$expected{ticket13} = <<EOF;
Queue: General
Subject: foo' bar
Owner: 
Content: blah'boo
ENDOFCONTENT
EOF


$expected{'ticket14'} = <<EOF;
Queue: General
Subject: 
Owner: 
Requestor: bobby
EOF
$expected{'ticket15'} = <<EOF;
Queue: General
Subject: 
Owner: 
Requestor: tommy
EOF
$expected{'ticket16'} = <<EOF;
Queue: General
Subject: 
Owner: suzie
Requestor: tommy
EOF
$expected{'ticket17'} = <<EOF;
Queue: General
Subject: Foo "bar" baz
Owner: suzie
Requestor: tommy
EOF
$expected{'ticket18'} = <<EOF;
Queue: General
Subject: Foo "bar" baz
Owner: suzie
Requestor: tommy
EOF
$expected{'ticket19'} = <<EOF;
Queue: General
Subject: 'Foo bar' baz
Owner: suzie
Requestor: tommy
EOF




$action->Parse(Content =>$commas);
$action->Parse(Content =>$sparse_commas);
$action->Parse(Content => $tabs);

my %got;
foreach (@{ $action->{'create_tickets'} }) {
  $got{$_} = $action->{'templates'}->{$_};
}

foreach my $id ( sort keys %expected ) {
    ok(exists($got{"create-$id"}), "template exists for $id");
    is($got{"create-$id"}, $expected{$id}, "template is correct for $id");
}


}

my $workflow_queue = RT::Test->load_or_create_queue( Name => 'Workflow' );
ok( $workflow_queue && $workflow_queue->id, 'created the queue the workflow runs in' );

my $other_queue = RT::Test->load_or_create_queue( Name => 'Other' );
ok( $other_queue && $other_queue->id, 'created the queue the delegate has no rights on' );

my $delegate = RT::Test->load_or_create_user(
    Name     => 'workflow-admin',
    Password => 'password',
);
ok( $delegate && $delegate->id, 'created the delegated queue admin' );

ok(
    RT::Test->set_rights(
        {   Principal => $delegate,
            Object    => $workflow_queue,
            Right     => [
                qw(ShowTicket CreateTicket ModifyTicket CommentOnTicket
                    ShowTemplate ModifyTemplate ShowScrips ModifyScrips)
            ],
        },
    ),
    'granted the delegate queue admin rights on the workflow queue only'
);

ok( !$delegate->PrincipalObj->HasRight( Object => RT->System, Right => 'SuperUser' ),
    'delegate is not a superuser' );

# Without ExecuteCode the delegate can only author Simple templates, so the templates
# below reach the other queue without interpolating code.
ok( !$delegate->PrincipalObj->HasRight( Object => RT->System, Right => 'ExecuteCode' ),
    'delegate cannot execute code' );

my $delegate_cu = RT::CurrentUser->new($delegate);

my $trigger = RT::Test->create_ticket(
    Queue   => $workflow_queue,
    Subject => 'workflow trigger',
);

my $other_ticket = RT::Test->create_ticket(
    Queue   => $other_queue,
    Subject => 'ticket in the other queue',
);

my $trigger_as_delegate = RT::Ticket->new($delegate_cu);
$trigger_as_delegate->Load( $trigger->id );
ok( $trigger_as_delegate->CurrentUserCanSee, 'delegate can see the trigger ticket' );

diag 'The delegate cannot reach the other queue directly';

my $direct_create = RT::Ticket->new($delegate_cu);
my ( $direct_id, undef, $direct_msg ) = $direct_create->Create(
    Queue   => $other_queue->id,
    Subject => 'direct create',
);
ok( !$direct_id, 'delegate cannot create a ticket in the other queue' );
is( $direct_msg, "No permission to create tickets in the queue 'Other'",
    'the direct create is denied' );

my $other_as_delegate = RT::Ticket->new($delegate_cu);
$other_as_delegate->Load( $other_ticket->id );
is( $other_as_delegate->id, $other_ticket->id,
    'loaded the other queue ticket by id as the delegate' );
ok( !$other_as_delegate->CurrentUserCanSee,
    'delegate cannot see the other queue ticket' );

my ( $moved, $move_msg ) = $other_as_delegate->SetQueue( $workflow_queue->id );
ok( !$moved, 'delegate cannot move the other queue ticket' );
is( $move_msg, 'Permission Denied', 'the direct move is denied' );

my $denied = "A template in the Workflow queue can only create or update "
    . "tickets in that queue. Contact your RT admin for additional rights.";

diag 'A queue-local template cannot create a ticket in another queue';

my ( $create_id, $create_msg ) = save_template(
    $delegate_cu,
    'Cross Queue Create',
    '===Create-Ticket: cross',
    'Queue: ' . $other_queue->Name,
    'Subject: created by the delegate',
    'Content: created by the delegate',
    'ENDOFCONTENT',
);
ok( !$create_id, 'delegate cannot save a template that creates in another queue' );
is( $create_msg, $denied, 'the cross queue create is denied' );

diag 'A queue-local template cannot update a ticket in another queue by id';

my ( $update_id, $update_msg ) = save_template(
    $delegate_cu,
    'Cross Queue Update',
    '===Update-Ticket: ' . $other_ticket->id,
    'Subject: taken by the delegate',
);
ok( !$update_id, 'delegate cannot save a template that updates a ticket by id' );
is( $update_msg, $denied, 'the cross queue update is denied' );

diag 'A queue-local template cannot move its own queue ticket to another queue';

my $local_ticket = RT::Test->create_ticket(
    Queue   => $workflow_queue,
    Subject => 'ticket in the workflow queue',
);

my ( $move_id, $move_denied_msg ) = save_template(
    $delegate_cu,
    'Cross Queue Move',
    '===Update-Ticket: ' . $local_ticket->id,
    'Queue: ' . $other_queue->Name,
);
ok( !$move_id, 'delegate cannot save a template that moves a ticket out of the queue' );
is( $move_denied_msg, $denied, 'the cross queue move is denied' );

diag 'A template is confined to its own queue whatever its author can reach';

my $both_queues = RT::Test->load_or_create_user(
    Name     => 'both-queues-admin',
    Password => 'password',
);
ok(
    RT::Test->add_rights(
        {   Principal => $both_queues,
            Object    => $workflow_queue,
            Right     => [qw(ShowTicket CreateTicket ModifyTicket ShowTemplate ModifyTemplate)],
        },
        {   Principal => $both_queues,
            Object    => $other_queue,
            Right     => [qw(ShowTicket CreateTicket ModifyTicket ShowTemplate ModifyTemplate)],
        },
    ),
    'granted the second admin rights on both queues'
);
ok( $both_queues->PrincipalObj->HasRight(
    Object => $other_queue, Right => 'ModifyTicket' ),
    'the second admin can modify tickets in the other queue directly' );
ok( !$both_queues->PrincipalObj->HasRight(
    Object => RT->System, Right => 'ModifyTemplate' ),
    'but holds no system wide ModifyTemplate' );

my ( $both_id, $both_msg ) = save_template(
    RT::CurrentUser->new($both_queues),
    'Both Queues Create',
    '===Create-Ticket: cross',
    'Queue: ' . $other_queue->Name,
    'Subject: created by an admin of both queues',
    'Content: created by an admin of both queues',
    'ENDOFCONTENT',
);
ok( !$both_id, 'an author with rights on the other queue is confined to this one' );
is( $both_msg, $denied, 'the cross queue create is denied' );

diag 'Field names are read the way the action reads them';

# The action lowercases field names and strips hyphens, so these all mean Queue.
for my $field ( 'queue', 'QUEUE', 'Qu-eue' ) {
    my ( $id, $msg ) = save_template(
        $delegate_cu,
        "Cross Queue Move $field",
        '===Update-Ticket: ' . $local_ticket->id,
        $field . ': ' . $other_queue->Name,
    );
    ok( !$id, "delegate cannot reach another queue with a '$field' field" );
    is( $msg, $denied, "the '$field' field is denied" );
}

diag 'A Queue line in a ticket body is not a directive';

# Content runs to ENDOFCONTENT, so the second Queue line is body text, not a field.
my ( $body_id, $body_msg ) = save_template(
    $delegate_cu,
    'Queue Named In Body',
    '===Create-Ticket: local',
    'Queue: ' . $workflow_queue->Name,
    'Subject: mentions another queue',
    'Content: Please file your next request in',
    'Queue: ' . $other_queue->Name,
    'ENDOFCONTENT',
);
ok( $body_id,
    "delegate can save a template whose body names another queue: $body_msg" );

diag 'Comma separated templates are checked too';

my ( $csv_id, $csv_msg ) = save_template(
    $delegate_cu,
    'Cross Queue CSV',
    'id,Queue,Subject',
    'cross,' . $other_queue->Name . ',created by the delegate',
);
ok( !$csv_id, 'delegate cannot save a csv template that creates in another queue' );
is( $csv_msg, $denied, 'the cross queue csv create is denied' );

diag 'An ordinary template is not mistaken for a workflow';

my ( $prose_id, $prose_msg ) = save_template(
    $delegate_cu,
    'Ordinary Prose',
    'Subject: We got your request',
    '',
    'Hi there. Thanks for writing in and someone will be with you shortly.',
);
ok( $prose_id, "delegate can save an ordinary template: $prose_msg" );

diag 'Editing a saved template is checked the same way';

my ( $local_id, $local_msg ) = save_template(
    $delegate_cu,
    'Local Update',
    '===Update-Ticket: ' . $local_ticket->id,
    'Subject: updated by the workflow',
);
ok( $local_id, "delegate can save a template confined to its own queue: $local_msg" );

my $saved = RT::Template->new($delegate_cu);
$saved->Load($local_id);
my ( $edited, $edit_msg ) = $saved->SetContent(
    join( "\n",
        '===Update-Ticket: ' . $other_ticket->id,
        'Subject: taken by the delegate',
        '',
    )
);
ok( !$edited, 'delegate cannot edit a template to reach another queue' );
is( $edit_msg, $denied, 'the edit is denied' );

diag 'The check does not depend on the user being able to read the template';

# Without ShowTemplate, Queue and Type read as undef, so a check that reads them the
# ordinary way would skip itself.
my $no_show = RT::Test->load_or_create_user(
    Name     => 'no-show-admin',
    Password => 'password',
);
ok(
    RT::Test->add_rights(
        {   Principal => $no_show,
            Object    => $workflow_queue,
            Right     => ['ModifyTemplate'],
        },
    ),
    'granted ModifyTemplate without ShowTemplate'
);
ok( !$no_show->PrincipalObj->HasRight(
    Object => $workflow_queue, Right => 'ShowTemplate' ),
    'the user cannot see templates in the queue' );

my $unreadable = RT::Template->new( RT::CurrentUser->new($no_show) );
$unreadable->Load($local_id);
is( $unreadable->id, $local_id, 'the user can still load the template by id' );
ok( !$unreadable->ObjectId, 'but reads no queue from it' );

my ( $no_show_edited, $no_show_msg ) = $unreadable->SetContent(
    join( "\n",
        '===Update-Ticket: ' . $other_ticket->id,
        'Subject: taken by the delegate',
        '',
    )
);
ok( !$no_show_edited,
    'a user who cannot read the template still cannot reach another queue' );
is( $no_show_msg, $denied, 'the edit is denied' );

diag 'A globally granted ModifyTemplate reaches every queue';

my $global_admin = RT::Test->load_or_create_user(
    Name     => 'global-template-admin',
    Password => 'password',
);
ok( $global_admin && $global_admin->id, 'created the global template admin' );

# add_rights, not set_rights, so the delegate's queue grants survive.
ok(
    RT::Test->add_rights(
        {   Principal => $global_admin,
            Object    => RT->System,
            Right     => [qw(ShowTemplate ModifyTemplate)],
        },
    ),
    'granted the global admin ModifyTemplate on the system'
);

ok( !$global_admin->PrincipalObj->HasRight( Object => RT->System, Right => 'SuperUser' ),
    'global admin is not a superuser' );
ok( !$global_admin->PrincipalObj->HasRight( Object => RT->System, Right => 'ExecuteCode' ),
    'global admin cannot execute code' );

ok( $global_admin->PrincipalObj->HasRight(
    Object => $workflow_queue, Right => 'ModifyTemplate' ),
    'global admin can write templates in the workflow queue' );

my $global_admin_cu = RT::CurrentUser->new($global_admin);

my ( $global_create_id, $global_create_msg ) = save_template(
    $global_admin_cu,
    'Global Admin Create',
    '===Create-Ticket: cross',
    'Queue: ' . $other_queue->Name,
    'Subject: created by the global admin',
    'Content: created by the global admin',
    'ENDOFCONTENT',
);
ok( $global_create_id,
    "global admin can save a queue template that creates in another queue: $global_create_msg" );

my ( $global_update_id, $global_update_msg ) = save_template(
    $global_admin_cu,
    'Global Admin Update',
    '===Update-Ticket: ' . $other_ticket->id,
    'Subject: updated by the global admin',
);
ok( $global_update_id,
    "global admin can save a queue template that updates a ticket in another queue: $global_update_msg" );

diag 'The Queue argument is still checked';

# 6.0 templates take ObjectId, and Queue is only kept for backward compatibility
my $by_queue = RT::Template->new($delegate_cu);
my ( $by_queue_id, $by_queue_msg ) = $by_queue->Create(
    Queue   => $workflow_queue->Id,
    Name    => 'Cross Queue Create By Queue',
    Type    => 'Simple',
    Content => join( "\n", '===Create-Ticket: cross', 'Queue: ' . $other_queue->Name, 'ENDOFCONTENT', '' ),
);
ok( !$by_queue_id, 'delegate cannot save a cross queue template passing Queue' );
is( $by_queue_msg, $denied, 'the cross queue create is denied' );

diag 'The queue admin UI cannot save a template that reaches another queue';

ok( $delegate->PrincipalObj->GrantRight( Object => $workflow_queue, Right => 'SeeQueue' ),
    'granted SeeQueue on the workflow queue' );
ok( $delegate->PrincipalObj->GrantRight( Object => RT->System, Right => 'ShowConfigTab' ),
    'granted ShowConfigTab' );

my ( $baseurl, $m ) = RT::Test->started_ok;
ok( $m->login( 'workflow-admin', 'password' ), 'logged in as the delegate' );

$m->get_ok( $baseurl . '/Admin/Queues/Template.html?Create=1&id=' . $workflow_queue->Id );
$m->submit_form_ok(
    {   form_name => 'ModifyTemplate',
        fields    => {
            Name    => 'Cross Queue Update Via UI',
            Type    => 'Simple',
            Content => join( "\n", '===Update-Ticket: ' . $other_ticket->Id, 'Subject: taken by the delegate', '' ),
        },
    },
    'submitted a template that updates a ticket in another queue'
);
$m->text_contains( $denied, 'the UI shows why the template was refused' );

my $via_ui = RT::Template->new( RT->SystemUser );
$via_ui->LoadByCols( Name => 'Cross Queue Update Via UI', ObjectId => $workflow_queue->Id );
ok( !$via_ui->Id, 'the template was not saved' );

diag 'The workflow still runs against its own queue';

my $scrip = RT::Scrip->new($delegate_cu);
my ( $scrip_id, $scrip_msg ) = $scrip->Create(
    Queue          => $workflow_queue->id,
    Description    => 'Local Update',
    ScripCondition => 'On Comment',
    ScripAction    => 'Create Tickets',
    Template       => $local_id,
);
ok( $scrip_id, "delegate created a Create Tickets scrip: $scrip_msg" );

my ( $comment_id, $comment_msg ) = $trigger_as_delegate->Comment(
    Content => 'run the workflow',
);
ok( $comment_id, "delegate triggered the workflow: $comment_msg" );

$local_ticket->Load( $local_ticket->id );
is( $local_ticket->Subject, 'updated by the workflow',
    'the workflow updated the ticket in its own queue' );

$other_ticket->Load( $other_ticket->id );
is( $other_ticket->Queue, $other_queue->id,
    'the other queue ticket did not move' );
is( $other_ticket->Subject, 'ticket in the other queue',
    'the other queue ticket did not change' );

$other_as_delegate = RT::Ticket->new($delegate_cu);
$other_as_delegate->Load( $other_ticket->id );
ok( !$other_as_delegate->CurrentUserCanSee,
    'delegate still cannot see the other queue ticket' );

sub save_template {
    my ( $current_user, $name, @content ) = @_;

    my $template = RT::Template->new($current_user);
    return $template->Create(
        ObjectId => $workflow_queue->Id,
        Name     => $name,
        Type     => 'Simple',
        Content  => join( "\n", @content, '' ),
    );
}

done_testing();
