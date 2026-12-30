use strict;
use warnings;

use HTTP::Request::Common;
use RT::Test tests => undef;

my ( $url, $m ) = RT::Test->started_ok;
ok( $m->login(), 'logged in' );

my $cf = RT::Test->load_or_create_custom_field(
    Name       => 'Notes',
    LookupType => RT::Ticket->CustomFieldLookupType,
    Type       => 'FreeformSingle',
    Queue      => 0,
);
my $txn_cf = RT::Test->load_or_create_custom_field(
    Name       => 'Actor',
    LookupType => RT::Transaction->CustomFieldLookupType,
    Type       => 'FreeformSingle',
    ObjectId   => 0,
);
my ( $ret, $msg ) = $txn_cf->AddToObject( RT::Queue->new( RT->SystemUser ) );
ok( $ret, 'Added txn cf Actor globally' );

my %default_values = (
    InitialPriority                                                       => 50,
    FinalPriority                                                         => 100,
    Starts                                                                => '2022-02-01 12:00:00',
    Due                                                                   => '2022-02-14 12:00:00',
    RT::Interface::Web::GetCustomFieldInputName( CustomField => $cf )     => 'default notes',
    RT::Interface::Web::GetCustomFieldInputName( CustomField => $txn_cf ) => 'default actor',
);

$m->get_ok( $url . '/Admin/Queues/DefaultValues.html?id=1' );
$m->submit_form_ok(
    {
        form_name => 'ModifyDefaultValues',
        fields    => \%default_values,
        button    => 'Update',
    }
);

for my $msg (
    'Default value of InitialPriority changed from (no value) to Medium',
    'Default value of FinalPriority changed from (no value) to High',
    'Default value of Starts changed from (no value) to 2022-02-01 12:00:00',
    'Default value of Due changed from (no value) to 2022-02-14 12:00:00',
    'Default values changed from (no value) to default notes',
    'Default values changed from (no value) to default actor',
    )
{
    $m->text_contains($msg);
}

my $form = $m->form_name('ModifyDefaultValues');
for my $field ( sort keys %default_values ) {
    is( $form->find_input($field)->value, $default_values{$field}, "$field value on default values page" );
}

$m->goto_create_ticket(1);
$form = $m->form_name('TicketCreate');
for my $field ( sort keys %default_values ) {
    is( $form->find_input($field)->value, $default_values{$field}, "$field value on create page" );
}

my $queue = RT::Test->load_or_create_queue( Name => 'Hidden queue' );
ok( $queue->id, 'created a queue' );

my $catalog = RT::Catalog->new( RT->SystemUser );
ok( $catalog->Create( Name => 'Hidden catalog' ), 'created a catalog' );

my $ticket_cf = RT::Test->load_or_create_custom_field(
    Name       => 'Delegate notes',
    LookupType => RT::Ticket->CustomFieldLookupType,
    Type       => 'FreeformSingle',
    Queue      => 0,
);
ok( $ticket_cf->id, 'created a global ticket custom field' );

my $asset_cf = RT::CustomField->new( RT->SystemUser );
ok( $asset_cf->Create( Name => 'Serial', LookupType => RT::Asset->CustomFieldLookupType, Type => 'FreeformSingle' ),
    'created an asset custom field' );
ok( $asset_cf->AddToObject( RT::Catalog->new( RT->SystemUser ) ), 'applied it globally' );

my $delegate = RT::Test->load_or_create_user( Name => 'delegate', Password => 'password' );
ok( $delegate->id, 'created a user' );
ok( $delegate->PrincipalObj->GrantRight( Right => 'ShowConfigTab', Object => RT->System ), 'granted ShowConfigTab' );
ok( $delegate->PrincipalObj->GrantRight( Right => 'SeeCustomField', Object => RT->System ), 'granted SeeCustomField' );

for my $right (qw/SeeQueue AdminQueue/) {
    ok( !$delegate->HasRight( Right => $right, Object => $queue ), "no $right on the queue" );
}
ok( !$delegate->HasRight( Right => 'AdminCatalog',    Object => $catalog ),  'no AdminCatalog on the catalog' );
ok( !$delegate->HasRight( Right => 'AdminCustomField', Object => RT->System ), 'no AdminCustomField' );

ok( $m->login( 'delegate', 'password', logout => 1 ), 'logged in as the delegate' );

diag 'default values of a queue the delegate has no rights on';
{
    my $page = $url . '/Admin/Queues/DefaultValues.html';

    $m->get( $page . '?id=' . $queue->id );
    is( $m->status, 403, 'page is forbidden' );
    $m->warning_like( qr/Permission Denied/ );

    $m->request(
        POST(
            $page,
            [   id              => $queue->id,
                Update          => 'Save Changes',
                InitialPriority => 50,
                RT::Interface::Web::GetCustomFieldInputName(
                    Object      => RT::Ticket->new( RT->SystemUser ),
                    CustomField => $ticket_cf,
                    Grouping    => 'Basics',
                ) => 'injected default',
            ],
            Referer => $page . '?id=' . $queue->id,
        )
    );
    is( $m->status, 403, 'update is forbidden' );
    $m->warning_like( qr/Permission Denied/ );

    my $check = RT::Queue->new( RT->SystemUser );
    $check->Load( $queue->id );
    ok( !$check->FirstAttribute('DefaultValues'),            'no default values were stored' );
    ok( !$check->FirstAttribute('CustomFieldDefaultValues'), 'no custom field default values were stored' );
}

$m->no_warnings_ok;

diag 'default values of a catalog the delegate has no rights on';
{
    my $page = $url . '/Admin/Assets/Catalogs/DefaultValues.html';

    $m->get( $page . '?id=' . $catalog->id );
    is( $m->status, 403, 'page is forbidden' );
    $m->warning_like( qr/Permission Denied/ );

    $m->request(
        POST(
            $page,
            [   id     => $catalog->id,
                Update => 'Save Changes',
                RT::Interface::Web::GetCustomFieldInputName(
                    Object      => RT::Asset->new( RT->SystemUser ),
                    CustomField => $asset_cf,
                ) => 'injected default',
            ],
            Referer => $page . '?id=' . $catalog->id,
        )
    );
    is( $m->status, 403, 'update is forbidden' );
    $m->warning_like( qr/Permission Denied/ );

    my $check = RT::Catalog->new( RT->SystemUser );
    $check->Load( $catalog->id );
    ok( !$check->FirstAttribute('CustomFieldDefaultValues'), 'no custom field default values were stored' );
}

$m->no_warnings_ok;

diag 'global default values of a custom field the delegate cannot administer';
{
    $m->get_ok( $url . '/Admin/CustomFields/Modify.html?id=' . $ticket_cf->id );
    $m->submit_form_ok(
        {   form_name => 'ModifyCustomField',
            fields    => { 'Default-' . $ticket_cf->id . '-Value' => 'injected default' },
            button    => 'Update',
        },
        'submitted the custom field form'
    );

    my $system = RT::System->new( RT->SystemUser );
    ok( !$system->FirstAttribute('CustomFieldDefaultValues'), 'no global custom field default values were stored' );
}

$m->no_warnings_ok;

diag 'the same pages still work for users with the admin rights';
{
    ok( $delegate->PrincipalObj->GrantRight( Right => $_, Object => $queue ), "granted $_ on the queue" )
        for qw/SeeQueue AdminQueue/;
    ok( $delegate->PrincipalObj->GrantRight( Right => 'AdminCatalog', Object => $catalog ),
        'granted AdminCatalog on the catalog' );

    $m->get_ok( $url . '/Admin/Queues/DefaultValues.html?id=' . $queue->id );
    $m->submit_form_ok(
        {   form_name => 'ModifyDefaultValues',
            fields    => {
                InitialPriority => 50,
                RT::Interface::Web::GetCustomFieldInputName( CustomField => $ticket_cf ) => 'chosen default',
            },
            button => 'Update',
        },
        'submitted the queue default values form'
    );

    my $check = RT::Queue->new( RT->SystemUser );
    $check->Load( $queue->id );
    is( $check->DefaultValue('InitialPriority'), 50, 'queue default priority was stored' );
    is( $check->FirstAttribute('CustomFieldDefaultValues')->Content->{ $ticket_cf->id },
        'chosen default', 'queue custom field default was stored' );

    $m->get_ok( $url . '/Admin/Assets/Catalogs/DefaultValues.html?id=' . $catalog->id );
    $m->submit_form_ok(
        {   form_name => 'ModifyDefaultValues',
            fields    => {
                RT::Interface::Web::GetCustomFieldInputName( CustomField => $asset_cf ) => 'chosen default',
            },
            button => 'Update',
        },
        'submitted the catalog default values form'
    );

    my $catalog_check = RT::Catalog->new( RT->SystemUser );
    $catalog_check->Load( $catalog->id );
    is( $catalog_check->FirstAttribute('CustomFieldDefaultValues')->Content->{ $asset_cf->id },
        'chosen default', 'catalog custom field default was stored' );
}

$m->no_warnings_ok;

diag 'global custom field default values still work for a custom field admin';
{
    ok( $m->login( 'root', 'password', logout => 1 ), 'logged in as root' );
    $m->get_ok( $url . '/Admin/CustomFields/Modify.html?id=' . $ticket_cf->id );
    $m->submit_form_ok(
        {   form_name => 'ModifyCustomField',
            fields    => { 'Default-' . $ticket_cf->id . '-Value' => 'chosen default' },
            button    => 'Update',
        },
        'submitted the custom field form'
    );

    my $system = RT::System->new( RT->SystemUser );
    is( $system->FirstAttribute('CustomFieldDefaultValues')->Content->{ $ticket_cf->id },
        'chosen default', 'global custom field default was stored' );
}

done_testing;
