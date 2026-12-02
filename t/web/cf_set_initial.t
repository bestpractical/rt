use strict;
use warnings;

use RT::Test tests => undef, config => q{
    Set( %CustomFieldGroupings,
        'RT::Ticket' => { 'General'        => [ Links => ['Ticket Links CF'] ] },
        'RT::Asset'  => { 'General assets' => [ Links => ['Asset Links CF'] ] },
    );
};
my ($baseurl, $m) = RT::Test->started_ok;

ok $m->login, 'logged in';

my $cf = RT::CustomField->new( RT->SystemUser );
my ($cfid, $msg) = $cf->Create(
    Name => 'Test Set Initial CF',
    Queue => '0',
    Type => 'FreeformSingle',
);

my $multi_cf = RT::CustomField->new( RT->SystemUser );
my ($multi_cfid) = $multi_cf->Create(
    Name => 'Multi Set Initial CF',
    Queue => '0',
    Type => 'FreeformMultiple',
);

my $tester = RT::Test->load_or_create_user( Name => 'tester', Password => '123456' );
RT::Test->set_rights(
    { Principal => $tester->PrincipalObj,
      Right => [qw(SeeQueue ShowTicket CreateTicket)],
    },
);
ok $m->login( $tester->Name, 123456, logout => 1), 'logged in';

diag "check that we have no CFs on the create"
    ." ticket page when user has no SetInitialCustomField right";
{
    $m->submit_form( form_name => "CreateTicketInQueue" );
    $m->content_lacks('Test Set Initial CF', 'has no CF input');
    $m->content_lacks('Multi Set Initial CF', 'has no CF input');

    my $form = $m->form_name("TicketCreate");
    my $edit_field = "Object-RT::Ticket--CustomField-$cfid-Value";
    ok !$form->find_input( $edit_field ), 'no form field on the page';
    my $multi_field = "Object-RT::Ticket--CustomField-$multi_cfid-Values";
    ok !$form->find_input( $multi_field ), 'no form field on the page';

    $m->submit_form(
        form_name => "TicketCreate",
        fields => { Subject => 'test' },
        button => 'SubmitTicket',
    );
    $m->content_like(qr/Ticket \d+ created/, "a ticket is created succesfully");

    $m->content_lacks('Test Set Initial CF', 'has no CF on the page');
    $m->content_lacks('Multi Set Initial CF', 'has no CF on the page');
    $m->follow_link( text => 'Custom Fields');
    $m->content_lacks('Test Set Initial CF', 'has no CF field');
    $m->content_lacks('Multi Set Initial CF', 'has no CF field');
}

RT::Test->set_rights(
    { Principal => $tester->PrincipalObj,
      Right => [qw(SeeQueue ShowTicket CreateTicket SetInitialCustomField)],
    },
);

diag "check that we have the CF on the create"
    ." ticket page when user has SetInitialCustomField but no SeeCustomField";
{
    $m->submit_form( form_name => "CreateTicketInQueue" );
    $m->content_contains('Test Set Initial CF', 'has CF input');
    $m->content_contains('Multi Set Initial CF', 'has CF input');

    my $form = $m->form_name("TicketCreate");
    my $edit_field = "Object-RT::Ticket--CustomField-$cfid-Value";
    ok $form->find_input( $edit_field ), 'has form field on the page';
    my $multi_field = "Object-RT::Ticket--CustomField-$multi_cfid-Values";
    ok $form->find_input( $multi_field ), 'has form field on the page';

    $m->submit_form(
        form_name => "TicketCreate",
        fields => {
            $edit_field => 'yatta',
            $multi_field => 'hiro',
            Subject => 'test 2',
        },
        button => 'SubmitTicket',
    );
    $m->content_like(qr/Ticket \d+ created/, "a ticket is created succesfully");
    if (my ($id) = $m->content =~ /Ticket (\d+) created/) {
        my $ticket = RT::Ticket->new(RT->SystemUser);
        my ($ok, $msg) = $ticket->Load($id);
        ok($ok, "loaded ticket $id");
        is($ticket->Subject, 'test 2', 'subject is correct');
        is($ticket->FirstCustomFieldValue('Test Set Initial CF'), 'yatta', 'CF was set correctly');
        is($ticket->FirstCustomFieldValue('Multi Set Initial CF'), 'hiro', 'CF was set correctly');
    }

    $m->content_lacks('Test Set Initial CF', 'has no CF on the page');
    $m->content_lacks('Multi Set Initial CF', 'has no CF on the page');
    $m->follow_link( text => 'Custom Fields');
    $m->content_lacks('Test Set Initial CF', 'has no CF edit field');
    $m->content_lacks('Multi Set Initial CF', 'has no CF edit field');
}

diag "check that we have Links grouping CFs on the create pages"
    ." when user has SetInitialCustomField but no SeeCustomField";
{
    my $ticket_cf = RT::CustomField->new( RT->SystemUser );
    my ( $ret, $msg ) = $ticket_cf->Create( Name => 'Ticket Links CF', Queue => 0, Type => 'FreeformSingle' );
    ok $ret, "created CF Ticket Links CF: $msg";

    my $asset_cf = RT::CustomField->new( RT->SystemUser );
    ( $ret, $msg ) = $asset_cf->Create(
        Name       => 'Asset Links CF',
        LookupType => RT::Asset->CustomFieldLookupType,
        Type       => 'FreeformSingle',
    );
    ok $ret, "created CF Asset Links CF: $msg";
    ( $ret, $msg ) = $asset_cf->AddToObject( RT::Catalog->new( RT->SystemUser ) );
    ok $ret, "applied CF Asset Links CF: $msg";

    RT::Test->set_rights(
        {   Principal => $tester->PrincipalObj,
            Right     => [qw(SeeQueue ShowTicket CreateTicket ShowCatalog ShowAsset CreateAsset SetInitialCustomField)],
        },
    );

    $m->get_ok('/Ticket/Create.html?Queue=General');
    my $ticket_field = "Object-RT::Ticket--CustomField:Links-" . $ticket_cf->id . "-Value";
    ok $m->form_name('TicketCreate')->find_input($ticket_field), 'has ticket Links CF input';
    $m->submit_form(
        form_name => 'TicketCreate',
        fields    => { Subject => 'test links cf', $ticket_field => 'ticket links value' },
        button    => 'SubmitTicket',
    );
    my ($ticket_id) = $m->content =~ /Ticket (\d+) created/;
    ok $ticket_id, 'created ticket';
    my $ticket = RT::Ticket->new( RT->SystemUser );
    $ticket->Load($ticket_id);
    is $ticket->FirstCustomFieldValue('Ticket Links CF'), 'ticket links value', 'ticket Links CF set on create';

    my $catalog = RT::Catalog->new( RT->SystemUser );
    $catalog->Load('General assets');
    $m->get_ok( '/Asset/Create.html?Catalog=' . $catalog->id );
    my $asset_field = "Object-RT::Asset--CustomField:Links-" . $asset_cf->id . "-Value";
    ok $m->form_name('CreateAsset')->find_input($asset_field), 'has asset Links CF input';
    $m->submit_form(
        form_name => 'CreateAsset',
        fields    => { Name => 'test links cf', $asset_field => 'asset links value' },
    );
    my ($asset_id) = $m->content =~ /Asset #(\d+) created/;
    ok $asset_id, 'created asset';
    my $asset = RT::Asset->new( RT->SystemUser );
    $asset->Load($asset_id);
    is $asset->FirstCustomFieldValue('Asset Links CF'), 'asset links value', 'asset Links CF set on create';
}

done_testing;
