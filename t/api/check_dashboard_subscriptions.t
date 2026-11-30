use strict;
use warnings;

use File::Path qw(make_path);
use File::Spec;
use File::Temp;

my $local_root;
BEGIN { $local_root = File::Temp::tempdir( CLEANUP => 1 ) }

use RT::Test tests => undef, config => "Set( \$MasonLocalComponentRoot, '$local_root' );";

my $script = "$RT::SbinPath/rt-check-dashboard-subscriptions";

sub run_check {
    my %args = @_;
    return RT::Test->run_and_capture( command => $script, %args );
}

# Parse the report into { subscription id => [ problems ] }, plus the
# summary line.
sub parse_report {
    my $output = shift;

    my ( %report, $current );
    for my $line ( split /\n/, $output ) {
        if ( $line =~ /^Subscription #(\d+)$/ ) {
            $current = $1;
            $report{$current} = [];
        }
        elsif ( $line =~ /^  Problem    : (.*)$/ ) {
            push @{ $report{$current} }, $1;
        }
    }
    my ($summary) = $output =~ /^((?:No subscription|Found \d+ subscription).*)$/m;
    return ( \%report, $summary );
}

sub create_dashboard {
    my %args = @_;

    my $dashboard = RT::Dashboard->new( RT->SystemUser );
    my ( $ok, $msg ) = $dashboard->Create(
        Name        => $args{Name},
        PrincipalId => $args{PrincipalId},
        Content     => {
            Elements => [
                {
                    Layout   => 'col-md-8, col-md-4',
                    Elements => [ $args{Portlets} || [], [] ],
                }
            ],
        },
    );
    ok( $ok, "created dashboard $args{Name}: $msg" );
    return $dashboard;
}

sub subscribe {
    my ( $user, $dashboard, %content ) = @_;

    my $subscription = RT::DashboardSubscription->new( RT->SystemUser );
    my ( $ok, $msg ) = $subscription->Create(
        UserId      => $user->Id,
        DashboardId => $dashboard->Id,
        Content     => {
            Frequency => 'daily',
            Hour      => '06:00',
            Monday    => 1,
            %content,
        },
    );
    ok( $ok, 'subscribed ' . $user->Name . ' to ' . $dashboard->Name . ": $msg" );
    return $subscription->Id;
}

RT::Test->set_rights();

diag 'No subscriptions';
{
    my ( $exit, $output ) = run_check();
    is( $exit >> 8, 0, 'exit status 0' );
    my ( $report, $summary ) = parse_report($output);
    is_deeply( $report, {}, 'no subscriptions reported' );
    is( $summary, 'No subscription problems found.', 'summary line' );
}

my $root  = RT::Test->load_or_create_user( Name => 'root' );
my $alice = RT::Test->load_or_create_user( Name => 'alice', Privileged => 1 );
my $bob   = RT::Test->load_or_create_user( Name => 'bob',   Privileged => 1 );
my $carol = RT::Test->load_or_create_user( Name => 'carol', Privileged => 1 );
my $dave  = RT::Test->load_or_create_user( Name => 'dave',  Privileged => 1 );
my $erin  = RT::Test->load_or_create_user( Name => 'erin',  Privileged => 1 );

my $group = RT::Test->load_or_create_group( 'Dashboard Group', Members => [$carol] );
my $other_group = RT::Test->load_or_create_group( 'Other Group' );

RT::Test->add_rights(
    { Principal => $carol, Right => [qw(SeeDashboard SeeOwnDashboard)] },
    { Principal => $carol, Right => 'SeeGroupDashboard', Object => $group },
);

my $bob_search = RT::SavedSearch->new( RT->SystemUser );
my ( $ok, $msg ) = $bob_search->Create(
    PrincipalId => $bob->Id,
    Type        => 'Ticket',
    Name        => 'Bob search',
    Content     => { Query => "Status = 'new'" },
);
ok( $ok, "created bob's saved search: $msg" );

my $system_dashboard = create_dashboard( Name => 'System', PrincipalId => RT->System->Id );
my $selfservice_dashboard = create_dashboard( Name => 'SelfService', PrincipalId => RT->System->Id );
my $alice_dashboard = create_dashboard( Name => 'Alice personal', PrincipalId => $alice->Id );
my $bob_dashboard = create_dashboard( Name => 'Bob personal', PrincipalId => $bob->Id );
my $carol_dashboard = create_dashboard( Name => 'Carol personal', PrincipalId => $carol->Id );
my $group_dashboard = create_dashboard( Name => 'Group', PrincipalId => $group->Id );
my $other_group_dashboard = create_dashboard( Name => 'Other group', PrincipalId => $other_group->Id );
my $disabled_dashboard = create_dashboard( Name => 'Disabled', PrincipalId => RT->System->Id );
my $deleted_dashboard = create_dashboard( Name => 'Deleted', PrincipalId => RT->System->Id );
my $bob_search_dashboard = create_dashboard(
    Name        => 'Bob search',
    PrincipalId => RT->System->Id,
    Portlets    => [ { portlet_type => 'search', id => $bob_search->Id, description => 'Ticket: Bob search' } ],
);

my %sub = (
    alice_system      => subscribe( $alice, $system_dashboard ),
    alice_selfservice => subscribe( $alice, $selfservice_dashboard ),
    alice_personal    => subscribe( $alice, $alice_dashboard ),
    alice_bob         => subscribe( $alice, $bob_dashboard ),
    alice_group       => subscribe( $alice, $group_dashboard ),
    alice_never       => subscribe( $alice, $system_dashboard, Frequency => 'never' ),
    carol_system      => subscribe( $carol, $system_dashboard ),
    carol_personal    => subscribe( $carol, $carol_dashboard ),
    carol_group       => subscribe( $carol, $group_dashboard ),
    carol_other_group => subscribe( $carol, $other_group_dashboard ),
    carol_disabled    => subscribe( $carol, $disabled_dashboard ),
    carol_deleted     => subscribe( $carol, $deleted_dashboard ),
    carol_bob_search  => subscribe( $carol, $bob_search_dashboard ),
    root_bob          => subscribe( $root, $bob_dashboard ),
    dave_system       => subscribe( $dave, $system_dashboard ),
    erin_system       => subscribe( $erin, $system_dashboard ),
    erin_never        => subscribe( $erin, $system_dashboard, Frequency => 'never' ),
    disabled_sub      => subscribe( $alice, $system_dashboard ),
);

( $ok, $msg ) = $disabled_dashboard->SetDisabled(1);
ok( $ok, "disabled dashboard: $msg" );

ok( RT->DatabaseHandle->dbh->do( 'DELETE FROM Dashboards WHERE id = ?', undef, $deleted_dashboard->Id ),
    'deleted dashboard row' );

( $ok, $msg ) = $dave->SetDisabled(1);
ok( $ok, "disabled dave: $msg" );

( $ok, $msg ) = $erin->SetPrivileged(0);
ok( $ok, "made erin unprivileged: $msg" );

my $disabled_sub = RT::DashboardSubscription->new( RT->SystemUser );
$disabled_sub->Load( $sub{disabled_sub} );
( $ok, $msg ) = $disabled_sub->SetDisabled(1);
ok( $ok, "disabled subscription: $msg" );

my $render_warning = 'Rendering the dashboard produced a warning '
    . '(the same warning rt-email-dashboards would encounter): '
    . 'Permission denied: User #' . $carol->Id
    . ' does not have rights to load container user #' . $bob->Id;

my %expected = (
    $sub{alice_system}   => ['System dashboard but subscriber lacks the SeeDashboard right'],
    $sub{alice_personal} => ['Personal dashboard but subscriber lacks the SeeOwnDashboard right'],
    $sub{alice_bob}      => [
        "Dashboard is owned by user 'bob' (id " . $bob->Id . "); users cannot view other users' personal dashboards"
    ],
    $sub{alice_group} => [
        "Dashboard is owned by group 'Dashboard Group' (id " . $group->Id . ") but subscriber is not a member of that group"
    ],
    $sub{carol_other_group} => [
        "Dashboard is owned by group 'Other Group' (id " . $other_group->Id . ") but subscriber is not a member of that group"
    ],
    $sub{carol_disabled} => ['Dashboard is disabled; rt-email-dashboards skips disabled dashboards'],
    $sub{carol_deleted}  => [ 'Dashboard id ' . $deleted_dashboard->Id . ' not found (deleted?)' ],
    $sub{carol_bob_search} => [$render_warning],
    $sub{erin_system}      => ['Subscriber is unprivileged; rt-email-dashboards skips unprivileged users'],
);

diag 'All active subscriptions';
{
    my ( $exit, $output ) = run_check();
    is( $exit >> 8, 1, 'exit status 1 when problems found' );
    my ( $report, $summary ) = parse_report($output);
    is_deeply( $report, \%expected, 'reported problems match' ) or diag $output;
    is( $summary, 'Found 9 subscriptions with problems.', 'summary line' );

    my $container_warning = 'does not have rights to load container user #' . $bob->Id;
    my $count = () = $output =~ /\Q$container_warning\E/g;
    is( $count, 1, 'render warning printed only as a problem, not also logged' );
}

diag '--include-disabled';
{
    my ( $exit, $output ) = run_check( user => 'alice', 'include-disabled' => 1 );
    is( $exit >> 8, 1, 'exit status 1 when problems found' );
    my ( $report, $summary ) = parse_report($output);
    is_deeply(
        $report,
        {   ( map { $sub{$_} => $expected{ $sub{$_} } } qw(alice_system alice_personal alice_bob alice_group) ),
            $sub{disabled_sub} => ['System dashboard but subscriber lacks the SeeDashboard right'],
        },
        'disabled subscription checked along with active ones'
    ) or diag $output;
    is( $summary, 'Found 5 subscriptions with problems.', 'summary line' );
}

diag 'Group member without SeeGroupDashboard';
{
    RT::Test->add_rights( { Principal => $alice, Right => 'SeeDashboard' } );
    ( $ok, $msg ) = $group->AddMember( $alice->Id );
    ok( $ok, "added alice to group: $msg" );

    my ( $exit, $output ) = run_check( user => 'alice' );
    is( $exit >> 8, 1, 'exit status 1 when problems found' );
    my ( $report, $summary ) = parse_report($output);
    is_deeply(
        $report,
        {   $sub{alice_personal} => $expected{ $sub{alice_personal} },
            $sub{alice_bob}      => $expected{ $sub{alice_bob} },
            $sub{alice_group}    => [
                "Dashboard is owned by group 'Dashboard Group' (id " . $group->Id
                    . ") but subscriber lacks the SeeGroupDashboard right on that group"
            ],
        },
        'only alice subscriptions reported, group right problem detected'
    ) or diag $output;
    is( $summary, 'Found 3 subscriptions with problems.', 'summary line' );
}

diag 'Render aborts after rights checks pass';
{
    my $callback_dir = File::Spec->catdir( $local_root, qw(Callbacks Test Dashboards Render.html) );
    make_path($callback_dir);
    open my $fh, '>', File::Spec->catfile( $callback_dir, 'Initial' ) or die $!;
    print $fh <<'EOF';
<%INIT>
my $dashboard = RT::Dashboard->new( RT->SystemUser );
$dashboard->Load( $ARGSRef->{id} );
Abort('Test abort') if $dashboard->Name eq 'Aborting';
die "Test exception\n" if $dashboard->Name eq 'Dying';
</%INIT>
<%ARGS>
$ARGSRef => {}
</%ARGS>
EOF
    close $fh;

    my $aborting_dashboard = create_dashboard( Name => 'Aborting', PrincipalId => RT->System->Id );
    my $carol_aborting     = subscribe( $carol, $aborting_dashboard );
    my $dying_dashboard    = create_dashboard( Name => 'Dying', PrincipalId => RT->System->Id );
    my $carol_dying        = subscribe( $carol, $dying_dashboard );

    my ( $exit, $output ) = run_check( user => 'carol' );
    is( $exit >> 8, 1, 'exit status 1 when problems found' );
    my ( $report, $summary ) = parse_report($output);
    is_deeply(
        $report,
        {   ( map { $sub{$_} => $expected{ $sub{$_} } } qw(carol_other_group carol_disabled carol_deleted carol_bob_search) ),
            $carol_aborting => [
                'Rendering the dashboard aborted with "Test abort"; '
                    . 'rt-email-dashboards would email this error page instead of the dashboard'
            ],
            $carol_dying => [
                'Rendering the dashboard raised an exception, '
                    . 'so rt-email-dashboards would not send it: Test exception'
            ],
        },
        'abort and exception during render reported'
    ) or diag $output;
    is( $summary, 'Found 6 subscriptions with problems.', 'summary line' );
}

diag '--no-render';
{
    my ( $exit, $output ) = run_check( user => 'carol', 'no-render' => 1 );
    is( $exit >> 8, 1, 'exit status 1 when problems found' );
    my ( $report, $summary ) = parse_report($output);
    is_deeply(
        $report,
        { map { $sub{$_} => $expected{ $sub{$_} } } qw(carol_other_group carol_disabled carol_deleted) },
        'render problems not reported'
    ) or diag $output;
    is( $summary, 'Found 3 subscriptions with problems.', 'summary line' );
}

diag 'Denied by CurrentUserCanSee alone';
{
    my $overlay_root = File::Temp::tempdir( CLEANUP => 1 );
    make_path( File::Spec->catdir( $overlay_root, 'RT' ) );
    open my $fh, '>', File::Spec->catfile( $overlay_root, qw(RT Dashboard_Local.pm) ) or die $!;
    print $fh <<'EOF';
package RT::Dashboard;
no warnings 'redefine';
my $orig = \&CurrentUserCanSee;
*CurrentUserCanSee = sub {
    my $self = shift;
    return 0 if ( $self->__Value('Name') // '' ) eq 'Hidden';
    return $orig->( $self, @_ );
};
1;
EOF
    close $fh;

    my $hidden_dashboard = create_dashboard( Name => 'Hidden', PrincipalId => RT->System->Id );
    my $carol_hidden     = subscribe( $carol, $hidden_dashboard );

    local $ENV{PERL5LIB} = join ':', $overlay_root, $ENV{PERL5LIB} // ();
    my ( $exit, $output ) = run_check( user => 'carol', 'no-render' => 1 );
    is( $exit >> 8, 1, 'exit status 1 when problems found' );
    my ($report) = parse_report($output);
    is_deeply(
        $report->{$carol_hidden},
        [   'Subscriber cannot see the dashboard for a reason this script does not diagnose; '
                . 'rt-email-dashboards would email a "Permission Denied" page instead of the dashboard'
        ],
        'denial reported with --no-render when only CurrentUserCanSee fails'
    ) or diag $output;
}

diag 'Recipient context';
{
    ( $ok, $msg ) = $carol->SetEmailAddress('carol@example.com');
    ok( $ok, "set carol's email address: $msg" );
    ( $ok, $msg ) = $bob->SetEmailAddress('bob@example.com');
    ok( $ok, "set bob's email address: $msg" );
    my $frank = RT::Test->load_or_create_user( Name => 'frank' );

    RT::Test->add_rights( { Principal => $carol, Right => 'SeeOwnSavedSearch' } );

    my $carol_search = RT::SavedSearch->new( RT->SystemUser );
    ( $ok, $msg ) = $carol_search->Create(
        PrincipalId => $carol->Id,
        Type        => 'Ticket',
        Name        => 'Carol search',
        Content     => { Query => "Status = 'new'" },
    );
    ok( $ok, "created carol's saved search: $msg" );

    my $carol_search_dashboard = create_dashboard(
        Name        => 'Carol search',
        PrincipalId => RT->System->Id,
        Portlets    => [ { portlet_type => 'search', id => $carol_search->Id, description => 'Ticket: Carol search' } ],
    );
    my $recipient_sub = subscribe(
        $carol, $carol_search_dashboard,
        Context    => 'recipient',
        Recipients => { Users => [ $carol->Id, $bob->Id, $frank->Id ] },
    );

    my ( $exit, $output ) = run_check( user => 'carol' );
    my ($report) = parse_report($output);
    ok( !exists $report->{$recipient_sub}, 'rendered as subscriber by default' ) or diag $output;

    ( $exit, $output ) = run_check( user => 'carol', 'render-recipients' => 1 );
    is( $exit >> 8, 1, 'exit status 1 when problems found' );
    ($report) = parse_report($output);
    is_deeply(
        $report->{$recipient_sub},
        [   "Rendering the dashboard as recipient 'bob' produced a warning "
                . '(the same warning rt-email-dashboards would encounter): '
                . 'Permission denied: User #' . $bob->Id
                . ' does not have rights to load container user #' . $carol->Id,
            "Recipient 'frank' has no email address; rt-email-dashboards would skip this recipient",
        ],
        'problems reported per recipient'
    ) or diag $output;
}

diag '--no-render with --render-recipients';
{
    my ( $exit, $output ) = run_check( 'no-render' => 1, 'render-recipients' => 1 );
    is( $exit >> 8, 1, 'exit status 1 for conflicting options' );
    is( $output, "--no-render and --render-recipients cannot be used together\n", 'error message' );
}

diag 'Unknown user';
{
    my ( $exit, $output ) = run_check( user => 'nosuchuser' );
    is( $exit >> 8, 1, 'exit status 1 for unknown user' );
    is( $output, "Could not load user 'nosuchuser'\n", 'error message' );
}

done_testing;
