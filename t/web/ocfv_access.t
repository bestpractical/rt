
use strict;
use warnings;

use RT::Test tests => undef;

use RT;
my $logo;

BEGIN {
    $logo = -e $RT::StaticPath . '/images/bpslogo.png' ? 'bpslogo.png' : 'bplogo.gif';
}

use constant ImageFile => $RT::StaticPath . "/images/$logo";

use constant ImageFileContent => do {
    local $/;
    open my $fh, '<', ImageFile or die ImageFile . $!;
    binmode($fh);
    scalar <$fh>;
};

my $cf = RT::Test->load_or_create_custom_field(
    TypeComposite => 'Image-0',
    LookupType    => 'RT::Class-RT::Article',
    Name          => 'img' . $$,
    Description   => 'img',
    EntryHint     => 'Upload multiple images'
);
$cf->AddToObject( RT::Class->new( RT->SystemUser ) );
my $cf_id = $cf->Id;

my ( $url, $m ) = RT::Test->started_ok;
ok( $m->login, 'logged in' );

$m->follow_link_ok( { text => 'Articles', url_regex => qr!^/Articles/! }, 'UI -> Articles' );
$m->follow_link( text => 'Create' );
$m->submit_form_ok( { form_id => 'EditArticle', fields => { Class => 1, ClassChanged => 1 } } );
$m->title_is(qq/Create a new article/);

$m->content_like( qr/Upload multiple images/, 'has a upload image field' );

my $upload_field = "Object-RT::Article--CustomField-$cf_id-Upload";

diag("Uploading an image to $upload_field") if $ENV{TEST_VERBOSE};

$m->submit_form(
    form_name => "EditArticle",
    fields    => {
        $upload_field => ImageFile,
        Name          => 'Image Test ' . $$,
        Summary       => 'testing img cf creation',
    },
    button    => 'Submit',
);

$m->content_like( qr/Article \d+ created/, "an article was created succesfully" );

my $id = $1 if $m->content =~ /Article (\d+) created/;

$m->title_like( qr/Modify article #$id/, "Editing article $id" );

$m->follow_link( text => $logo );
$m->content_is( ImageFileContent, "it links to the uploaded image" );

my $user_a = RT::Test->load_or_create_user(
    Name         => 'user_a',
    Password     => 'password',
    EmailAddress => 'user_a@example.com',
);
ok( $user_a && $user_a->id, 'loaded or created user' );
$user_a->PrincipalObj->GrantRight( Right => $_ ) for qw/ShowArticle SeeCustomField/;

ok( $m->login( 'user_a', 'password', logout => 1 ) );

$m->get_ok( '/Articles/Article/Display.html?id=' . $id );
$m->follow_link_ok( { text => $logo } );
$m->content_is( ImageFileContent, 'Content of img custom field' );
my $download_url = $m->uri;

$user_a->PrincipalObj->RevokeRight( Right => 'SeeCustomField' );
$m->get_ok( '/Articles/Article/Display.html?id=' . $id );
$m->text_lacks( 'img' . $$, 'No img custom field' );
$m->get($download_url);
is( $m->status, 403, 'No access to cf download url' );
$m->warning_like( qr/Permission Denied/, "got a permission denied warning" );

my $open_queue   = RT::Test->load_or_create_queue( Name => 'Open' );
my $secret_queue = RT::Test->load_or_create_queue( Name => 'Secret' );
ok( $open_queue->id && $secret_queue->id, 'created queues' );

my $ticket_cf = RT::Test->load_or_create_custom_field(
    Name          => 'Ticket Image',
    TypeComposite => 'Image-0',
    LookupType    => RT::Ticket->CustomFieldLookupType,
);
ok( $ticket_cf->id, 'created ticket image CF' );
ok( $ticket_cf->AddToObject( RT::Queue->new( RT->SystemUser ) ), 'applied ticket CF globally' );

my $txn_cf = RT::Test->load_or_create_custom_field(
    Name          => 'Txn Image',
    TypeComposite => 'Image-0',
    LookupType    => RT::Transaction->CustomFieldLookupType,
);
ok( $txn_cf->id, 'created transaction image CF' );
ok( $txn_cf->AddToObject( RT::Queue->new( RT->SystemUser ) ), 'applied transaction CF globally' );

my $note_cf = RT::Test->load_or_create_custom_field(
    Name       => 'Ticket Note',
    Type       => 'FreeformSingle',
    LookupType => RT::Ticket->CustomFieldLookupType,
);
ok( $note_cf->id, 'created ticket freeform CF' );
ok( $note_cf->AddToObject( RT::Queue->new( RT->SystemUser ) ), 'applied ticket note CF globally' );

my $txn_note_cf = RT::Test->load_or_create_custom_field(
    Name       => 'Txn Note',
    Type       => 'FreeformSingle',
    LookupType => RT::Transaction->CustomFieldLookupType,
);
ok( $txn_note_cf->id, 'created transaction freeform CF' );
ok( $txn_note_cf->AddToObject( RT::Queue->new( RT->SystemUser ) ), 'applied transaction note CF globally' );

my $queue_cf = RT::Test->load_or_create_custom_field(
    Name          => 'Queue Image',
    TypeComposite => 'Image-0',
    LookupType    => 'RT::Queue',
);
ok( $queue_cf->id, 'created queue image CF' );
ok( $queue_cf->AddToObject( RT::Queue->new( RT->SystemUser ) ), 'applied queue CF globally' );

my $user_cf = RT::CustomField->new( RT->SystemUser );
{
    my ( $ok, $msg ) = $user_cf->Create(
        Name       => 'User Secret',
        LookupType => RT::User->CustomFieldLookupType,
        Type       => 'FreeformSingle',
    );
    ok( $ok, "created user CF: $msg" );
    ok( $user_cf->AddToObject( RT::User->new( RT->SystemUser ) ), 'applied user CF globally' );
}

my $attacker = RT::Test->load_or_create_user( Name => 'attacker', Password => 'password' );
ok( $attacker->id, 'created attacker' );

RT::Test->set_rights(
    {   Principal => $attacker,
        Right     => [qw(SeeCustomField ModifyCustomField)],
    },
    {   Principal => $attacker,
        Object    => $open_queue,
        Right     => [qw(SeeQueue ShowTicket CreateTicket ModifyTicket)],
    },
);

diag 'Set up the records the attacker must not reach';

my $secret_ticket = RT::Test->create_ticket(
    Queue   => $secret_queue->id,
    Subject => 'secret ticket',
);
{
    my ( $ok, $msg ) = $secret_ticket->AddCustomFieldValue(
        Field        => $ticket_cf->id,
        Value        => 'secret.png',
        LargeContent => ImageFileContent,
        ContentType  => 'image/png',
    );
    ok( $ok, "added image value to the secret ticket: $msg" );
}
my $secret_ocfv = $secret_ticket->CustomFieldValues( $ticket_cf->id )->First;
ok( $secret_ocfv->id, 'got the secret ticket value id' );

{
    my ( $ok, $msg ) = $secret_ticket->AddCustomFieldValue( Field => $note_cf->id, Value => 'secret note' );
    ok( $ok, "added a note value to the secret ticket: $msg" );
}

# A comment on a ticket the attacker *can* see: only the comment is hidden.
my $open_ticket = RT::Test->create_ticket(
    Queue   => $open_queue->id,
    Subject => 'ticket with a private comment',
);
my ( undef, undef, $comment_txn ) = $open_ticket->Comment( Content => 'private comment' );
ok( $comment_txn->id, 'commented on the open ticket' );
{
    my ( $ok, $msg ) = $comment_txn->AddCustomFieldValue(
        Field        => $txn_cf->id,
        Value        => 'comment.png',
        LargeContent => ImageFileContent,
        ContentType  => 'image/png',
    );
    ok( $ok, "added image value to the comment transaction: $msg" );
}
my $comment_ocfv = $comment_txn->CustomFieldValues( $txn_cf->id )->First;
ok( $comment_ocfv->id, 'got the comment transaction value id' );

{
    my ( $ok, $msg ) = $comment_txn->AddCustomFieldValue( Field => $txn_note_cf->id, Value => 'comment note' );
    ok( $ok, "added a note value to the comment transaction: $msg" );
}

for my $queue ( $secret_queue, $open_queue ) {
    my ( $ok, $msg ) = $queue->AddCustomFieldValue(
        Field        => $queue_cf->id,
        Value        => $queue->Name . '.png',
        LargeContent => ImageFileContent,
        ContentType  => 'image/png',
    );
    ok( $ok, "added image value to the " . $queue->Name . " queue: $msg" );
}
my $secret_queue_ocfv = $secret_queue->CustomFieldValues( $queue_cf->id )->First;
my $open_queue_ocfv   = $open_queue->CustomFieldValues( $queue_cf->id )->First;
ok( $secret_queue_ocfv->id && $open_queue_ocfv->id, 'got the queue value ids' );

my $root = RT::User->new( RT->SystemUser );
$root->Load('root');
{
    my ( $ok, $msg ) = $root->AddCustomFieldValue( Field => $user_cf->id, Value => 'root secret' );
    ok( $ok, "added a value to root's user CF: $msg" );
}
my $root_ocfv = $root->CustomFieldValues( $user_cf->id )->First;
ok( $root_ocfv->id, "got root's user CF value id" );

diag 'Confirm RT itself considers those records invisible to the attacker';

my $attacker_user = RT::CurrentUser->new($attacker);
{
    my $t = RT::Ticket->new($attacker_user);
    $t->Load( $secret_ticket->id );
    ok( !$t->CurrentUserCanSee, 'attacker cannot see the secret ticket' );

    my $txn = RT::Transaction->new($attacker_user);
    $txn->Load( $comment_txn->id );
    ok( !$txn->CurrentUserCanSee, 'attacker cannot see the comment transaction' );
}

my $agent = RT::Test::Web->new;
ok( $agent->login( 'attacker', 'password' ), 'logged in as attacker' );

diag 'Values must not be downloadable by id';

$agent->get("$url/Download/CustomFieldValue/" . $secret_ocfv->id . "/secret.png");
is( $agent->status, 403, 'secret ticket value download is forbidden' );
isnt( $agent->content, ImageFileContent, 'secret ticket value content was not served' );
$agent->warning_like( qr/Permission Denied/, 'logged permission denied' );

$agent->get("$url/Download/CustomFieldValue/" . $comment_ocfv->id . "/comment.png");
is( $agent->status, 403, 'private comment value download is forbidden' );
isnt( $agent->content, ImageFileContent, 'private comment value content was not served' );
$agent->warning_like( qr/Permission Denied/, 'logged permission denied' );

$agent->get("$url/Download/CustomFieldValue/" . $secret_queue_ocfv->id . "/Secret.png");
is( $agent->status, 403, 'invisible queue value download is forbidden' );
isnt( $agent->content, ImageFileContent, 'invisible queue value content was not served' );
$agent->warning_like( qr/Permission Denied/, 'logged permission denied' );

{
    require MIME::Base64;
    my $auth = 'Basic ' . MIME::Base64::encode_base64( 'attacker:password', '' );

    $agent->get( "$url/REST/2.0/download/cf/" . $secret_ocfv->id, Authorization => $auth );
    is( $agent->status, 403, 'REST2 download of the secret ticket value is forbidden' );
    isnt( $agent->content, ImageFileContent, 'REST2 did not serve the secret ticket value' );

    $agent->get( "$url/REST/2.0/download/cf/" . $comment_ocfv->id, Authorization => $auth );
    is( $agent->status, 403, 'REST2 download of the private comment value is forbidden' );
    isnt( $agent->content, ImageFileContent, 'REST2 did not serve the private comment value' );
}

diag 'Values must not be deletable through an unrelated object';

my $own_ticket = RT::Ticket->new($attacker_user);
my ($own_id) = $own_ticket->Create( Queue => $open_queue->id, Subject => 'attacker ticket' );
ok( $own_id, 'attacker created their own ticket' );
{
    my ( $ok, $msg ) = $own_ticket->AddCustomFieldValue(
        Field        => $ticket_cf->id,
        Value        => 'mine.png',
        LargeContent => ImageFileContent,
        ContentType  => 'image/png',
    );
    ok( $ok, "attacker added their own image value: $msg" );
}
my $own_ocfv = $own_ticket->CustomFieldValues( $ticket_cf->id )->First;
ok( $own_ocfv->id, 'got the attacker value id' );

my $delete_field = "Object-RT::Ticket-$own_id-CustomField-" . $ticket_cf->id . "-DeleteValueIds";

$agent->post( "$url/Ticket/Display.html", { id => $own_id, $delete_field => $secret_ocfv->id } );
is( $agent->status, 200, 'submitted a foreign value id' );
ok( !ocfv_disabled( $secret_ocfv->id ), 'secret ticket value was not disabled' );

$agent->post( "$url/Ticket/Display.html", { id => $own_id, $delete_field => $root_ocfv->id } );
is( $agent->status, 200, 'submitted a user CF value id' );
ok( !ocfv_disabled( $root_ocfv->id ), "root's user CF value was not disabled" );

diag 'Values must not be writable through an unrelated object';

my $secret_note_field = "Object-RT::Ticket-" . $secret_ticket->id . "-CustomField-" . $note_cf->id . "-Values";

# The preferences page runs the custom field handler on every request.
$agent->post( "$url/Prefs/AboutMe.html", { $secret_note_field => 'pwned' } );
is( $agent->status, 200, 'submitted a ticket custom field from the preferences page' );
is( note_value( $secret_ticket, $note_cf ), 'secret note', 'secret ticket note was not overwritten' );

$agent->post( "$url/Ticket/Display.html", { id => $own_id, $secret_note_field => 'pwned' } );
is( $agent->status, 200, 'submitted a foreign ticket custom field while updating their own ticket' );
is( note_value( $secret_ticket, $note_cf ), 'secret note', 'secret ticket note was not overwritten' );

$agent->post( "$url/Ticket/Display.html",
    {   id => $own_id,
        "Object-RT::Ticket-" . $secret_ticket->id . "-CustomField-" . $note_cf->id . "-DeleteValues" =>
            'secret note',
    }
);
is( $agent->status, 200, 'submitted a delete of a foreign ticket custom field value' );
is( note_value( $secret_ticket, $note_cf ), 'secret note', 'secret ticket note was not deleted' );

$agent->post( "$url/Ticket/Display.html",
    {   id => $own_id,
        "Object-RT::Transaction-" . $comment_txn->id . "-CustomField-" . $txn_note_cf->id . "-Values" =>
            'pwned',
    }
);
is( $agent->status, 200, 'submitted a private comment custom field' );
is( note_value( $comment_txn, $txn_note_cf ), 'comment note', 'comment transaction note was not overwritten' );

# User custom field values are governed by ModifyCustomField.
my $root_field = "Object-RT::User-" . $root->id . "-CustomField-" . $user_cf->id . "-Values";
$agent->post( "$url/Prefs/AboutMe.html", { id => $root->id, $root_field => 'updated' } );
is( $agent->status, 200, 'submitted a user custom field' );
is( note_value( $root, $user_cf ), 'updated', 'ModifyCustomField allows updating a user CF value' );

diag 'The API refuses values on records the user cannot reach';

my $attacker_note_cf = RT::CustomField->new($attacker_user);
$attacker_note_cf->Load( $note_cf->id );

my $attacker_secret_ticket = RT::Ticket->new($attacker_user);
$attacker_secret_ticket->Load( $secret_ticket->id );

{
    my ( $ok, $msg ) = $attacker_note_cf->AddValueForObject(
        Object  => $attacker_secret_ticket,
        Content => 'pwned',
    );
    ok( !$ok, "AddValueForObject was refused: $msg" );

    is( note_value( $secret_ticket, $note_cf ), 'secret note', 'secret ticket note is untouched' );
}

{
    my ( $ok, $msg ) = $attacker_note_cf->DeleteValueForObject(
        Object  => $attacker_secret_ticket,
        Content => 'secret note',
    );
    ok( !$ok, "DeleteValueForObject was refused: $msg" );
    is( note_value( $secret_ticket, $note_cf ), 'secret note', 'secret ticket note is untouched' );
}

diag 'Rights cached for an atomic change stay with the ticket they came from';

{
    my $attacker_own_ticket = RT::Ticket->new($attacker_user);
    $attacker_own_ticket->Load($own_id);

    $attacker_own_ticket->Atomic(
        sub {
            ok( !$attacker_secret_ticket->CurrentUserCanSee,
                'secret ticket stays invisible while updating their own' );

            my ( $ok, $msg ) = $attacker_note_cf->AddValueForObject(
                Object  => $attacker_secret_ticket,
                Content => 'pwned',
            );
            ok( !$ok, "AddValueForObject was refused: $msg" );
        }
    );

    is( note_value( $secret_ticket, $note_cf ), 'secret note', 'secret ticket note is untouched' );
}

diag 'The legitimate paths still work';

$agent->get_ok( "$url/Download/CustomFieldValue/" . $own_ocfv->id . "/mine.png" );
is( $agent->content, ImageFileContent, 'attacker can download their own value' );

$agent->get_ok( "$url/Download/CustomFieldValue/" . $open_queue_ocfv->id . "/Open.png" );
is( $agent->content, ImageFileContent, 'attacker can download a value on a queue they can see' );

$agent->post( "$url/Ticket/Display.html", { id => $own_id, $delete_field => $own_ocfv->id } );
is( $agent->status, 200, 'submitted their own value id' );
ok( ocfv_disabled( $own_ocfv->id ), 'attacker can still delete their own value' );

$agent->post( "$url/Ticket/Display.html",
    { id => $own_id, "Object-RT::Ticket-$own_id-CustomField-" . $note_cf->id . "-Values" => 'my note' } );
is( $agent->status, 200, 'submitted a value on their own ticket' );
is( note_value( $own_ticket, $note_cf ), 'my note', 'attacker can still set a value on their own ticket' );

$agent->post( "$url/Prefs/AboutMe.html",
    { "Object-RT::User-" . $attacker->id . "-CustomField-" . $user_cf->id . "-Values" => 'my secret' } );
is( $agent->status, 200, 'submitted a value on their own user record' );
is( note_value( $attacker, $user_cf ), 'my secret', 'attacker can still set their own user CF value' );

sub note_value {
    my ( $object, $cf ) = @_;
    my $reloaded = ref($object)->new( RT->SystemUser );
    $reloaded->Load( $object->id );
    my $value = $reloaded->CustomFieldValues( $cf->id )->First;
    return $value ? $value->Content : undef;
}

sub ocfv_disabled {
    my $id = shift;
    my $ocfv = RT::ObjectCustomFieldValue->new( RT->SystemUser );
    $ocfv->Load($id);
    return $ocfv->__Value('Disabled');
}

done_testing;
