use warnings;
use strict;

use RT;
use RT::Test tests => undef;

my $q = RT::Queue->new($RT::SystemUser);
my ($id,$msg) =$q->Create(Name => "CF-Rights-".$$);
ok($id,$msg);

my $cf = RT::CustomField->new($RT::SystemUser);
($id,$msg) = $cf->Create(Name => 'CF-'.$$, Type => 'Select', MaxValues => '1', Queue => $q->id);
ok($id,$msg);


($id,$msg) =$cf->AddValue(Name => 'First');
ok($id,$msg);

my $u = RT::User->new($RT::SystemUser);
($id,$msg) = $u->Create( Name => 'User1', Privileged => 1 );
ok ($id,$msg);

($id,$msg) = $u->PrincipalObj->GrantRight( Object => $cf, Right => 'SeeCustomField' );
ok ($id,$msg);

my $ucf = RT::CustomField->new($u);
($id,$msg) = $ucf->Load( $cf->Id );
ok ($id,$msg);

my $cfv = $ucf->Values->First;

($id,$msg) = $cfv->SetName( 'First1' );
ok (!$id,$msg);

($id,$msg) = $u->PrincipalObj->GrantRight( Object => $cf, Right => 'AdminCustomFieldValues' );
ok ($id,$msg);

($id,$msg) = $cfv->SetName( 'First2' );
ok ($id,$msg);

($id,$msg) = $u->PrincipalObj->RevokeRight( Object => $cf, Right => 'AdminCustomFieldValues' );
ok ($id,$msg);

($id,$msg) = $u->PrincipalObj->GrantRight( Object => $cf, Right => 'AdminCustomField' );
ok ($id,$msg);

($id,$msg) = $cfv->SetName( 'First3' );
ok ($id,$msg);

my $queue = RT::Test->load_or_create_queue( Name => 'Support' );
ok( $queue->id, 'created a queue' );

my $lookup_cf = RT::Test->load_or_create_custom_field(
    Name  => 'Department',
    Type  => 'FreeformSingle',
    Queue => $queue->id,
);
ok( $lookup_cf->id, 'created a ticket custom field applied to the queue' );

my $delegate = RT::Test->load_or_create_user( Name => 'delegate' );
ok( $delegate->id, 'created a user' );
ok( $delegate->PrincipalObj->GrantRight( Right => 'SeeCustomField', Object => RT->System ),
    'granted SeeCustomField' );
ok( !$delegate->HasRight( Right => 'AdminCustomField', Object => RT->System ), 'no AdminCustomField' );

my $current_user = RT::CurrentUser->new($delegate);

diag 'lookup type of a custom field without AdminCustomField';
{
    my $as_delegate = RT::CustomField->new($current_user);
    $as_delegate->Load( $lookup_cf->id );
    is( $as_delegate->id, $lookup_cf->id, 'loaded the custom field as the delegate' );

    my ( $ok, $msg ) = $as_delegate->SetLookupType( RT::User->CustomFieldLookupType );
    ok( !$ok, 'the lookup type change was refused' );
    is( $msg, 'Permission Denied', 'refused with permission denied' );

    is( lookup_type($lookup_cf), RT::Ticket->CustomFieldLookupType, 'lookup type is unchanged' );
    is_deeply( [ applied_to($lookup_cf) ], [ $queue->id ], 'the custom field is still applied to the queue' );
}

diag 'lookup type of a custom field with AdminCustomField';
{
    ok( $delegate->PrincipalObj->GrantRight( Right => 'AdminCustomField', Object => RT->System ),
        'granted AdminCustomField' );

    my $as_delegate = RT::CustomField->new($current_user);
    $as_delegate->Load( $lookup_cf->id );

    my ( $ok, $msg ) = $as_delegate->SetLookupType( RT::User->CustomFieldLookupType );
    ok( $ok, 'changed the lookup type' ) or diag "error: $msg";
    is( lookup_type($lookup_cf), RT::User->CustomFieldLookupType, 'lookup type was changed' );
    is_deeply( [ applied_to($lookup_cf) ], [], 'applications of the custom field were dropped' );
}

sub lookup_type {
    my $record = RT::CustomField->new( RT->SystemUser );
    $record->Load( shift->id );
    return $record->LookupType;
}

sub applied_to {
    my $records = RT::ObjectCustomFields->new( RT->SystemUser );
    $records->Limit( FIELD => 'CustomField', VALUE => shift->id );
    return map { $_->ObjectId } @{ $records->ItemsArrayRef };
}

done_testing;
