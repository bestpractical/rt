use strict;
use warnings;

# Non-ASCII names given to the tools that parse their own command line

use RT::Test tests => undef;
use IPC::Run3 'run3';

my $name    = "Obs\x{142}uga";
my $encoded = Encode::encode( 'UTF-8', $name );

sub run_script {
    my ( $script, @args ) = @_;
    my $stdin = "new password\n";    # only rt-passwd reads it

    my $output;
    run3( [ "$RT::SbinPath/$script", @args ], \$stdin, \$output, \$output );
    DBIx::SearchBuilder::Record::Cachable->FlushCache;
    return $output;
}

my $queue = RT::Test->load_or_create_queue( Name => $name );
my $group = RT::Test->load_or_create_group($name);
my $user  = RT::Test->load_or_create_user( Name => $name, Password => 'password' );
my $cf    = RT::Test->load_or_create_custom_field( Name => $name, Type => 'FreeformSingle', Queue => 0 );

diag "rt-passwd";
{
    my $output = run_script( 'rt-passwd', $encoded );
    $user->Load( $user->Id );
    ok( $user->IsPassword('new password'), 'changed the password of the named user' ) or diag $output;
}

diag "rt-email-group-admin";
{
    my $output = run_script( 'rt-email-group-admin', '--create', $encoded, '--group', $encoded );
    my $action = RT::ScripAction->new( RT->SystemUser );
    $action->Load($name);
    is( $action->Argument, $group->Id, 'created the named action for the named group' ) or diag $output;
}

diag "rt-search-attributes";
{
    my ( $ok, $msg ) = $queue->SetAttribute( Name => 'Test', Content => $name );
    ok( $ok, $msg );
    my $output = run_script( 'rt-search-attributes', 'Test', "\$content eq '$encoded'" );
    like( $output, qr/^Name: Test$/m, 'found the attribute by its content' );
}

my $dir = File::Temp->newdir;

diag "rt-validate-aliases";
{
    # The queue name comes from the aliases file here
    open my $fh, '>', "$dir/aliases" or die $!;
    print $fh qq{obsluga: "|$RT::BinPath/rt-mailgate --queue '$encoded' --action correspond --url http://localhost/"\n};
    close $fh;

    # PERL_UNICODE=D makes perl decode the files it reads
    for my $unicode ( '', 'D' ) {
        local $ENV{PERL_UNICODE} = $unicode if $unicode;
        my $output = run_script( 'rt-validate-aliases', "$dir/aliases" );
        like( $output, qr/CorrespondAddress not set on $encoded, but in aliases as obsluga/, 'found the queue of the alias' );
    }

    my ( $ok, $msg ) = $queue->SetCorrespondAddress('obsluga@example.com');
    ok( $ok, $msg );
    my $output = run_script( 'rt-validate-aliases', "$dir/aliases" );
    unlike( $output, qr/points to queue/, 'the alias matches the address of the queue' );
}

diag "rt-dump-initialdata";
{
    my $output = run_script( 'rt-dump-initialdata', '--directory', "$dir/initialdata", '--limit-queues', $encoded );
    ok( -s "$dir/initialdata/initialdata.json", 'dumped the named queue' ) or diag $output;
}

diag "rt-serializer and rt-importer";
{
    my $output = run_script( 'rt-serializer', '--directory', "$dir/data", '--limit-queues', $encoded, '--limit-cfs', $encoded );
    ok( -s "$dir/data/001.dat", 'serialized the named queue and custom field' ) or diag $output;

    # The importer creates the field for the original ids if there is none
    $output = run_script( 'rt-importer', '--originalid', "$encoded id", "$dir/data" );
    my $original_id = RT::CustomField->new( RT->SystemUser );
    $original_id->LoadByName( Name => "$name id", LookupType => RT::Ticket->CustomFieldLookupType, ObjectId => 0 );
    ok( $original_id->Id, 'created the custom field with the given name' ) or diag $output;
}

done_testing;
