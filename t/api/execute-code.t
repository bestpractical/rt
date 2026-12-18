use strict;
use warnings;
use RT::Test tests => undef;

my $ticket = RT::Ticket->new(RT->SystemUser);
ok(
    $ticket->Create(
        Subject => 'blue lines',
        Queue   => 'General',
    )
);

my $attacker = RT::User->new(RT->SystemUser);
ok(
    $attacker->Create(
        Name       => 'attacker',
        Password   => 'foobar',
        Privileged => 1,
    )
);

my $template_as_attacker = RT::Template->new($attacker);

# can't create templates without ModifyTemplate
my ($ok, $msg) = $template_as_attacker->Create(
    Name    => 'Harmless, honest!',
    Content => "\nhello ;)",
    Type    => 'Perl',
);
ok(!$ok, 'permission to create denied');


# permit modifying templates but they must be simple
$attacker->PrincipalObj->GrantRight(Right => 'ShowTemplate', Object => $RT::System);
$attacker->PrincipalObj->GrantRight(Right => 'ModifyTemplate', Object => $RT::System);

($ok, $msg) = $template_as_attacker->Create(
    Name    => 'Harmless, honest!',
    Content => "\nhello ;)",
    Type    => 'Perl',
);
ok(!$ok, 'permission to create denied');


($ok, $msg) = $template_as_attacker->Create(
    Name    => 'Harmless, honest!',
    Content => "\nhello ;)",
    Type    => 'Simple',
);
ok($ok, 'created template now that we have ModifyTemplate');

($ok, $msg) = $template_as_attacker->SetType('Perl');
ok(!$ok, 'permission to update type to Perl denied');

my $template_as_root = RT::Template->new(RT->SystemUser);
$template_as_root->Load('Harmless, honest!');
is($template_as_root->Content, "\nhello ;)");
is($template_as_root->Type, 'Simple');

$template_as_root->Parse(TicketObj => $ticket);
is($template_as_root->MIMEObj->stringify_body, "hello ;)");


# update the content to include code (even though Simple won't parse it)

($ok, $msg) = $template_as_attacker->SetContent("\nYou are { (my \$message = 'bjarq') =~ tr/a-z/n-za-m/; \$message }!");
ok($ok, 'updating Content permitted since the template is Simple');

$template_as_root = RT::Template->new(RT->SystemUser);
$template_as_root->Load('Harmless, honest!');

is($template_as_root->Content, "\nYou are { (my \$message = 'bjarq') =~ tr/a-z/n-za-m/; \$message }!");
is($template_as_root->Type, 'Simple');

$template_as_root->Parse(TicketObj => $ticket);
is($template_as_root->MIMEObj->stringify_body, "You are { (my \$message = 'bjarq') =~ tr/a-z/n-za-m/; \$message }!");


# try again, why not
($ok, $msg) = $template_as_attacker->SetType('Perl');
ok(!$ok, 'permission to update type to Perl denied');


# now root will change the template to genuine code
$template_as_root = RT::Template->new(RT->SystemUser);
$template_as_root->Load('Harmless, honest!');
$template_as_root->SetType('Perl');
$template_as_root->SetContent("\n{ scalar reverse \$Ticket->Subject }");

$template_as_root->Parse(TicketObj => $ticket);
is($template_as_root->MIMEObj->stringify_body, "senil eulb");


# see if we can update anything
$template_as_attacker = RT::Template->new($attacker);
$template_as_attacker->Load('Harmless, honest!');

($ok, $msg) = $template_as_attacker->SetContent("\nYou are { (my \$message = 'bjarq') =~ tr/a-z/n-za-m/; \$message }!");
ok(!$ok, 'updating Content forbidden since the template is Perl');

# try again just to be absolutely sure it doesn't work
$template_as_root = RT::Template->new(RT->SystemUser);
$template_as_root->Load('Harmless, honest!');
$template_as_root->SetType('Perl');
$template_as_root->SetContent("\n{ scalar reverse \$Ticket->Subject }");

$template_as_root->Parse(TicketObj => $ticket);
is($template_as_root->MIMEObj->stringify_body, "senil eulb");

my $queue = RT::Test->load_or_create_queue( Name => 'Templates' );
ok( $queue && $queue->id, 'created the queue the templates live in' );

my $original = "Subject: original\n\nThe original content.\n";
my $payload  = "Subject: rewritten\n\n{ 'code the author is not allowed to run' }\n";

my $template_id = create_template( 'Perl Template', 'Perl', $original );

diag 'A user who cannot read a template still cannot put code in it';

# Without ShowTemplate, Type reads as undef, so a gate that reads Type the ordinary way
# would let code through.
my $writer = RT::Test->load_or_create_user(
    Name     => 'template-writer',
    Password => 'password',
);
ok(
    RT::Test->set_rights(
        {   Principal => $writer,
            Object    => $queue,
            Right     => ['ModifyTemplate'],
        },
    ),
    'granted ModifyTemplate on the queue and nothing else'
);
ok( !$writer->PrincipalObj->HasRight( Object => $queue, Right => 'ShowTemplate' ),
    'the writer cannot see templates in the queue' );
ok( !$writer->PrincipalObj->HasRight( Object => RT->System, Right => 'ExecuteCode' ),
    'the writer cannot execute code' );

my $writer_cu = RT::CurrentUser->new($writer);

my $as_writer = RT::Template->new($writer_cu);
$as_writer->Load($template_id);
is( $as_writer->id, $template_id, 'the writer can load the template by id' );
ok( !defined $as_writer->Type, 'but reads no type from it' );
is( $as_writer->__Value('Type'), 'Perl', 'while the stored type is still Perl' );

my ( $set, $set_msg ) = $as_writer->SetContent($payload);
ok( !$set, 'the writer cannot set the content of a Perl template' );
is( $set_msg, 'Permission Denied', 'SetContent is denied' );
is( stored_content($template_id), $original, 'the stored content is unchanged' );

diag 'The path the web UI takes is gated the same way';

# The template pages go through UpdateRecordObject, which has a gate of its own.
my @results = $as_writer->Update(
    AttributesRef => ['Content'],
    ARGSRef       => { Content => $payload },
);
is_deeply( \@results, ['Permission Denied'], 'the update is denied' );
is( stored_content($template_id), $original, 'the stored content is unchanged' );

diag 'A type that cannot be determined is treated as code';

# RT's upgrade steps convert a template with no Type to Perl.
my $null_type_id = create_template( 'No Type', 'Simple', $original );
ok( $RT::Handle->dbh->do(
    'UPDATE Templates SET Type = NULL WHERE id = ?', undef, $null_type_id ),
    'cleared the type of a template' );
DBIx::SearchBuilder::Record::Cachable->FlushCache;

my $null_type = RT::Template->new($writer_cu);
$null_type->Load($null_type_id);
my ( $null_set, $null_msg ) = $null_type->SetContent($payload);
ok( !$null_set, 'the writer cannot set the content of a template with no type' );
is( $null_msg, 'Permission Denied', 'SetContent is denied' );

diag 'An ordinary template is still writable';

my $simple_id = create_template( 'Simple Template', 'Simple', $original );

my $simple = RT::Template->new($writer_cu);
$simple->Load($simple_id);
my ( $simple_set, $simple_msg ) = $simple->SetContent("Subject: rewritten\n\nRewritten.\n");
ok( $simple_set, "the writer can set the content of a Simple template: $simple_msg" );

diag 'ExecuteCode is what the gate is asking for';

my $coder = RT::Test->load_or_create_user(
    Name     => 'template-coder',
    Password => 'password',
);
ok(
    RT::Test->add_rights(
        {   Principal => $coder,
            Object    => $queue,
            Right     => ['ModifyTemplate'],
        },
        {   Principal => $coder,
            Object    => RT->System,
            Right     => ['ExecuteCode'],
        },
    ),
    'granted ModifyTemplate and ExecuteCode, but not ShowTemplate'
);
ok( !$coder->PrincipalObj->HasRight( Object => $queue, Right => 'ShowTemplate' ),
    'the coder cannot see templates in the queue either' );

my $coder_cu = RT::CurrentUser->new($coder);

my $as_coder = RT::Template->new($coder_cu);
$as_coder->Load($template_id);
my ( $coder_set, $coder_msg ) = $as_coder->SetContent($payload);
ok( $coder_set, "a user with ExecuteCode can set the content: $coder_msg" );
is( stored_content($template_id), $payload, 'the stored content is the new content' );

diag 'DisallowExecuteCode holds for a user who cannot read the template';

# DisallowExecuteCode works through HasRight, which the gate only reaches when it reads
# the type correctly.
RT->Config->Set( DisallowExecuteCode => 1 );

my $restored = RT::Template->new( RT->SystemUser );
$restored->Load($template_id);
my ($restore_ok) = $restored->SetContent($original);
ok( $restore_ok, 'put the original content back' );

ok( !$coder->PrincipalObj->HasRight( Object => RT->System, Right => 'ExecuteCode' ),
    'nobody holds ExecuteCode while DisallowExecuteCode is set' );

my $disallowed = RT::Template->new($coder_cu);
$disallowed->Load($template_id);
my ( $disallowed_set, $disallowed_msg ) = $disallowed->SetContent($payload);
ok( !$disallowed_set, 'the same user cannot set the content once the config is set' );
is( $disallowed_msg, 'Permission Denied', 'SetContent is denied' );
is( stored_content($template_id), $original, 'the stored content is unchanged' );

RT->Config->Set( DisallowExecuteCode => 0 );

sub create_template {
    my ( $name, $type, $content ) = @_;

    my $template = RT::Template->new( RT->SystemUser );
    my ( $id, $msg ) = $template->Create(
        Queue   => $queue->id,
        Name    => $name,
        Type    => $type,
        Content => $content,
    );
    ok( $id, "created a $type template: $msg" );
    return $id;
}

sub stored_content {
    my $id = shift;

    my $stored = RT::Template->new( RT->SystemUser );
    $stored->Load($id);
    return $stored->Content;
}

done_testing;
