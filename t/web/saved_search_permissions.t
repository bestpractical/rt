use strict;
use warnings;

use RT::Test tests => undef;
my $user = RT::User->new(RT->SystemUser);
ok(
    $user->Create(
        Name       => 'foo',
        Privileged => 1,
        Password   => 'foobar'
    )
);

my ( $url, $m ) = RT::Test->started_ok;
ok( $m->login, 'root logged in' );
$m->get_ok( $url . '/Search/Build.html?Query=id<100' );
$m->submit_form(
    form_name => 'BuildQuery',
    fields    => { SavedSearchName => 'test' },
    button    => 'SavedSearchSave',
);
$m->content_contains( q{name="SavedSearchName" value="test"},
    'saved test search' );
my $id = ($m->form_number(3)->find_input('SavedSearchLoad')->possible_values)[1];
ok( $m->login( 'foo', 'foobar', logout => 1 ), 'logged in' );
$m->get_ok( $url . "/Search/Build.html?SavedSearchLoad=$id" );

my $message = q{No permission to load search};
$m->content_contains( $message, 'user foo can not load saved search of root' );

$m->warning_like( qr/User #\d+ does not have rights to load container user #\d+/, 'get warning' );

diag('Test RT System saved searches');
ok( $m->logout(), 'User foo logged out');
ok( $m->login(), 'root logged in' );
$m->get_ok( $url . '/Search/Build.html?Query=id<20' );
$m->submit_form(
    form_name => 'BuildQuery',
    fields    => { SavedSearchOwner => RT->System->Id, SavedSearchName => 'Less than 20' },
    button    => 'SavedSearchSave',
);
$id = ($m->form_number(3)->find_input('SavedSearchLoad')->possible_values)[3];
$m->content_contains( q{name="SavedSearchName" value="Less than 20"}, 'Saved Less than 20 search' );

ok( $m->login( 'foo', 'foobar', logout => 1 ), 'User foo logged in' );
$m->get_ok( $url . "/Search/Build.html?SavedSearchLoad=$id" );

$m->content_lacks( $message, 'user foo can load RT System system-wide searches' );

# Grant rights to display the saved search interface on Query Builder
ok($user->PrincipalObj->GrantRight(Object => RT->System, Right =>'LoadSavedSearch'),
    'Granted foo LoadSavedSearch');
ok($user->PrincipalObj->GrantRight(Object => RT->System, Right =>'SeeSavedSearch'),
    'Granted foo SeeSavedSearch');
$m->get_ok( $url . "/Search/Build.html?SavedSearchLoad=$id" );
$m->content_contains('Loaded saved search', 'User foo loaded RT System saved search' );

$m->get_ok( $url . "/Search/Build.html?SavedSearchLoad=$id" );
$m->content_lacks('name="SavedSearchSave"', 'Update button not shown to user foo' );

# Try to delete directly
$m->get_ok( $url
        . "/Search/Build.html?SavedSearchSetEnabled=1&SavedSearchEnabled=0&SavedSearchSave=1&SavedSearchOwner=1&SavedSearchId=$id"
);
$message = qq{No permission};
$m->content_contains( $message, 'user foo can not disable RT System saved search' );

ok($user->PrincipalObj->GrantRight(Object => RT->System, Right =>'AdminSavedSearch'),
    'Granted foo AdminSavedSearch');
$m->get_ok( $url
        . "/Search/Build.html?SavedSearchSetEnabled=1&SavedSearchEnabled=0&SavedSearchSave=1&SavedSearchOwner=1&SavedSearchId=$id"
);
$message = qq{Updated saved search};
$m->content_contains( $message, 'user foo disabled RT saved search' );

diag 'A saved search may only be moved to a container the user could have created it in';
{
    my $mover        = RT::Test->load_or_create_user( Name => 'mover',        Password => 'password' );
    my $mover_victim = RT::Test->load_or_create_user( Name => 'mover-victim', Password => 'password' );

    # Deliberately withheld: AdminSavedSearch, which gates the system container.
    for my $user ( $mover, $mover_victim ) {
        ok( $user->PrincipalObj->GrantRight( Object => RT->System, Right => $_ ), 'granted ' . $user->Name . " $_" )
            for qw/SeeOwnSavedSearch AdminOwnSavedSearch SeeSavedSearch SeeGroupSavedSearch
            LoadSavedSearch CreateSavedSearch ShowTicket/;
    }

    my $outsiders = RT::Group->new( RT->SystemUser );
    my ( $ok, $msg ) = $outsiders->CreateUserDefinedGroup( Name => 'Move outsiders' );
    ok( $ok, "created a group the mover does not belong to: $msg" );
    ok( $outsiders->AddMember( $mover_victim->PrincipalId ), 'victim is a member' );

    my $insiders = RT::Group->new( RT->SystemUser );
    ( $ok, $msg ) = $insiders->CreateUserDefinedGroup( Name => 'Move insiders' );
    ok( $ok, "created a group the mover does belong to: $msg" );
    ok( $insiders->AddMember( $mover->PrincipalId ), 'mover is a member' );

    # On this group only, so the system container stays out of reach
    ok( $mover->PrincipalObj->GrantRight( Object => $insiders, Right => 'AdminGroupSavedSearch' ),
        'granted mover AdminGroupSavedSearch on that group' );

    my $mover_cu = RT::CurrentUser->new($mover);
    my $mine     = $mover->PrincipalId;
    my $theirs   = $mover_victim->PrincipalId;
    my $outside  = $outsiders->PrincipalId;
    my $inside   = $insiders->PrincipalId;
    my $system   = RT->System->Id;

    my $principal_of = sub {
        my $record = RT::SavedSearch->new( RT->SystemUser );
        $record->Load(shift);
        return $record->__Value('PrincipalId');
    };

    my $create = sub {
        my ( $principal, $name ) = @_;
        my $record = RT::SavedSearch->new($mover_cu);
        my ( $ok, $msg ) = $record->Create( Name => $name, PrincipalId => $principal );
        return ( $record, $ok, $msg );
    };

    my $n = 0;
    for my $principal ( $system, $theirs, $outside ) {
        my ( undef, $direct, $direct_msg ) = $create->( $principal, 'Direct' . $n );
        ok( !$direct, "cannot create a saved search under principal $principal: $direct_msg" );

        my ( $record, $ok, $msg ) = $create->( $mine, 'Mine' . $n++ );
        ok( $ok, "created a personal saved search: $msg" );

        my ( $moved, $moved_msg ) = $record->SetPrincipalId($principal);
        ok( !$moved, "cannot move a saved search to principal $principal: $moved_msg" );
        is( $principal_of->( $record->Id ), $mine, "the saved search is still under $mine" );
    }

    my $record;
    ( $record, $ok, $msg ) = $create->( $mine, 'Movable' );
    ok( $ok, "created a personal saved search: $msg" );

    my ( $moved, $moved_msg ) = $record->SetPrincipalId($inside);
    ok( $moved, "moved a saved search into a group the user may create in: $moved_msg" );
    is( $principal_of->( $record->Id ), $inside, "the saved search is under $inside" );
    is( $record->PrincipalObj->Id,       $inside, "and the loaded saved search knows where it went" );

    my ( $back, $back_msg ) = $record->SetPrincipalId($mine);
    ok( $back, "and back to the user's own container: $back_msg" );
    is( $principal_of->( $record->Id ), $mine, "the saved search is back under $mine" );

    my ( $renamed, $renamed_msg ) = $record->SetName('Renamed');
    ok( $renamed, "renaming without moving still works: $renamed_msg" );

    my ( undef, $taken, $taken_msg ) = $create->( $inside, 'Renamed' );
    ok( $taken, "created a group saved search of the same name: $taken_msg" );

    my ( $dup, $dup_msg ) = $record->SetPrincipalId($inside);
    ok( !$dup, "cannot move the saved search onto a name already taken there: $dup_msg" );
    is( $dup_msg, 'Name in use', 'refused over the name, not the rights' );
    is( $principal_of->( $record->Id ), $mine, "the saved search is still under $mine" );

    # RT_System is exempt when moving, as it already is when creating
    my $system_made = RT::SavedSearch->new( RT->SystemUser );
    ( $ok, $msg ) = $system_made->Create( Name => 'System made', PrincipalId => $theirs );
    ok( $ok, "system user created a saved search under $theirs: $msg" );

    ( $moved, $moved_msg ) = $system_made->SetPrincipalId($outside);
    ok( $moved, "system user moved it to $outside: $moved_msg" );
    is( $principal_of->( $system_made->Id ), $outside, "the saved search is under $outside" );

    my $mover_m = RT::Test::Web->new;
    ok( $mover_m->login( 'mover', 'password' ), 'mover logged in' );

    # A logged-in user submitting RT's own form sends RT's own Referer, so the CSRF
    # heuristics never see these requests
    $mover_m->add_header( Referer => $url );

    $mover_m->get_ok( $url . '/Search/Build.html?Query=id>0' );
    $mover_m->submit_form_ok(
        {   form_name => 'BuildQuery',
            fields    => { SavedSearchName => 'Web search' },
            button    => 'SavedSearchSave',
        },
        'saved a personal search through the web UI'
    );

    my ($id) = $mover_m->content =~ /name="SavedSearchId" value="(\d+)"/;
    ok( $id, "web saved search id is $id" );
    is( $principal_of->($id), $mine, "saved search $id starts under $mine" );

    for my $principal ( $system, $theirs, $outside ) {
        $mover_m->get_ok( $url
                . '/Search/Build.html?SavedSearchSave=1&SavedSearchName=Web+search'
                . "&SavedSearchId=$id&SavedSearchOwner=$principal" );
        $mover_m->text_contains( 'Permission Denied', "the move to principal $principal was refused" );
        is( $principal_of->($id), $mine, "saved search $id is still under $mine" );
    }

    $mover_m->get_ok( $url
            . '/Search/Build.html?SavedSearchSave=1&SavedSearchName=Web+search'
            . "&SavedSearchId=$id&SavedSearchOwner=$inside" );
    is( $principal_of->($id), $inside, "saved search $id moved to a group the user may create in" );

    diag 'A saved search of another user or group cannot be read or changed by its id';

    my $create_searches = sub {
        my ( $label, $user_principal, $group_principal ) = @_;
        my %id;
        for my $spec (
            [ personal => $user_principal,  'Ticket',      { Query => "Subject LIKE '$label-personal'" } ],
            [ group    => $group_principal, 'Ticket',      { Query => "Subject LIKE '$label-group'" } ],
            [ chart    => $user_principal,  'TicketChart', { Query => "Subject LIKE '$label-chart'" } ],
            [ article  => $user_principal,  'Article',     { args  => { 'Article~' => "$label-article" } } ],
            )
        {
            my ( $key, $principal, $type, $content ) = @$spec;
            my $search = RT::SavedSearch->new( RT->SystemUser );
            my ( $ok, $msg ) = $search->Create(
                Name        => "$label $key",
                PrincipalId => $principal,
                Type        => $type,
                Content     => $content,
            );
            ok( $ok, "created the $label $key saved search: $msg" );
            $id{$key} = $search->Id;
        }
        return %id;
    };

    my $state_of = sub {
        my $record = RT::SavedSearch->new( RT->SystemUser );
        $record->Load(shift);
        return { map { $_ => $record->$_ } qw/Name PrincipalId Disabled Content/ };
    };

    my $requests = sub {
        my %id   = @_;
        my $save = 'Query=id>0&SavedSearchSave=1&SavedSearchName=changed';
        return (
            [ read  => personal => "/Search/Build.html?SavedSearchLoad=$id{personal}" ],
            [ read  => group    => "/Search/Build.html?SavedSearchLoad=$id{group}" ],
            [ read  => chart    => "/Search/Chart.html?SavedSearchLoad=$id{chart}" ],
            [ read  => article  => "/Articles/Article/Search.html?Load=1&LoadSavedSearch=SavedSearch-$id{article}" ],
            [ write => personal => "/Search/Build.html?$save&SavedSearchId=$id{personal}" ],
            [ write => group    => "/Search/Build.html?$save&SavedSearchId=$id{group}" ],
            [ write => chart    => "/Search/Chart.html?$save&SavedChartSearchId=$id{chart}" ],
            [ write => chart    => "/Search/Chart.html?Query=id>0&SavedSearchDelete=1&SavedChartSearchId=$id{chart}" ],
            [   write => article => '/Articles/Article/Search.html?Update=1&NewSearchName=changed&NewSearchDescription='
                    . "&CurrentSearch=SavedSearch-$id{article}"
            ],
            [ write => article  => "/Articles/Article/Search.html?Delete=1&CurrentSearch=SavedSearch-$id{article}" ],
            [   write => personal =>
                    "/Helpers/SavedSearchOptions?SavedSearchId=$id{personal}&SearchRefreshInterval=120"
            ],
        );
    };

    my %own = $create_searches->( 'own', $mine, $inside );
    for my $request ( $requests->(%own) ) {
        my ( $type, $key, $path ) = @$request;
        my $before = $state_of->( $own{$key} );
        $mover_m->get_ok( $url . $path );
        if ( $type eq 'read' ) {
            $mover_m->content_contains( "own-$key", "the user can read their own $key saved search with $path" );
        }
        else {
            ok( !eq_hash( $state_of->( $own{$key} ), $before ),
                "the user can change their own $key saved search with $path" );
        }
    }

    my %foreign = $create_searches->( 'foreign', $theirs, $outside );
    my %before  = map { $_ => $state_of->( $foreign{$_} ) } keys %foreign;
    for my $request ( $requests->(%foreign) ) {
        my ( $type, $key, $path ) = @$request;
        $mover_m->get_ok( $url . $path );
        $mover_m->content_unlike( qr/foreign[- ](?:personal|group|chart|article)/,
            "$path does not disclose the foreign $key saved search" );
        is_deeply( $state_of->( $foreign{$key} ), $before{$key},
            "$path does not change the foreign $key saved search" );
    }

    my @warnings = grep { !/Use of uninitialized value/ } $mover_m->get_warnings;
    ok( scalar @warnings, 'the refusals were logged' );
    my @unexpected = grep { !/does not have rights to load container|No permission to modify search/ } @warnings;
    is( scalar @unexpected, 0, 'no unexpected warnings' );
    diag "unexpected warning: $_" for @unexpected;

    # A SuperUser may still share a saved search system-wide
    my $admin = RT::Test->load_or_create_user( Name => 'admin', Password => 'password' );
    ok( $admin->PrincipalObj->GrantRight( Object => RT->System, Right => $_ ), "granted admin $_" )
        for qw/SuperUser LoadSavedSearch CreateSavedSearch/;

    my $super = RT::Test::Web->new;
    ok( $super->login( 'admin', 'password' ), 'admin logged in' );
    $super->add_header( Referer => $url );

    $super->get_ok( $url . '/Search/Build.html?Query=id>0' );
    $super->submit_form_ok(
        {   form_name => 'BuildQuery',
            fields    => { SavedSearchName => 'Admin search' },
            button    => 'SavedSearchSave',
        },
        'admin saved a personal search'
    );

    ($id) = $super->content =~ /name="SavedSearchId" value="(\d+)"/;
    ok( $id, "admin saved search id is $id" );

    $super->get_ok( $url
            . '/Search/Build.html?SavedSearchSave=1&SavedSearchName=Admin+search'
            . "&SavedSearchId=$id&SavedSearchOwner=$system" );
    is( $principal_of->($id), $system, "admin moved saved search $id to the system" );
}

done_testing;
