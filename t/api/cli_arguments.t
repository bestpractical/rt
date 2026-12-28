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

done_testing;
