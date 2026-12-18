use strict;
use warnings;
BEGIN { $ENV{'LANG'} = 'C' }

use RT::Test tests => undef;

use_ok('RT::SavedSearch');
use_ok('RT::SavedSearches');

use Test::Warn;

# Set up some infrastructure.  These calls are tested elsewhere.

my $searchuser = RT::User->new(RT->SystemUser);
my ($ret, $msg) = $searchuser->Create(Name => 'searchuser'.$$,
                    Privileged => 1,
                    EmailAddress => "searchuser\@p$$.example.com",
                    RealName => 'Search user');
ok($ret, "created searchuser: $msg");
$searchuser->PrincipalObj->GrantRight(Right => 'LoadSavedSearch');
$searchuser->PrincipalObj->GrantRight(Right => 'CreateSavedSearch');
$searchuser->PrincipalObj->GrantRight(Right => 'ModifySelf');

# This is the group whose searches searchuser should be able to see.
my $ingroup = RT::Group->new(RT->SystemUser);
$ingroup->CreateUserDefinedGroup(Name => 'searchgroup1'.$$);
$ingroup->AddMember($searchuser->Id);

diag('Check saved search rights');
my @create_objects = RT::SavedSearch->new($searchuser)->ObjectsForCreating;

is( scalar @create_objects, 1, 'Got one Privacy option for saving searches');
is( $create_objects[0]->Id, $searchuser->Id, 'Privacy option is personal saved search');

$searchuser->PrincipalObj->GrantRight(Right => 'EditSavedSearches',
                                      Object => $ingroup);
$searchuser->PrincipalObj->GrantRight(Right => 'ShowSavedSearches',
                                      Object => $ingroup);

@create_objects = RT::SavedSearch->new($searchuser)->ObjectsForCreating;
is( scalar @create_objects, 2, 'Got two Privacy options for saving searches');
is( $create_objects[1]->Id, $ingroup->Id, 'Second Privacy option is group saved search');

# This is the group whose searches searchuser should not be able to see.
my $outgroup = RT::Group->new(RT->SystemUser);
$outgroup->CreateUserDefinedGroup(Name => 'searchgroup2'.$$);
$outgroup->AddMember(RT->SystemUser->Id);

my $queue = RT::Queue->new(RT->SystemUser);
$queue->Create(Name => 'SearchQueue'.$$);
$searchuser->PrincipalObj->GrantRight(Right => 'SeeQueue', Object => $queue);
$searchuser->PrincipalObj->GrantRight(Right => 'ShowTicket', Object => $queue);
$searchuser->PrincipalObj->GrantRight(Right => 'OwnTicket', Object => $queue);


my $ticket = RT::Ticket->new(RT->SystemUser);
$ticket->Create(Queue => $queue->Id,
                Requestor => [ $searchuser->Name ],
                Owner => $searchuser,
                Subject => 'saved search test');


# Now start the search madness.
my $curruser = RT::CurrentUser->new($searchuser);
my $format = '\'   <b><a href="/Ticket/Display.html?id=__id__">__id__</a></b>/TITLE:#\',
\'<b><a href="/Ticket/Display.html?id=__id__">__Subject__</a></b>/TITLE:Subject\',
\'__Status__\',
\'__QueueName__\',
\'__OwnerName__\',
\'__Priority__\',
\'__NEWLINE__\',
\'\',
\'<small>__Requestors__</small>\',
\'<small>__CreatedRelative__</small>\',
\'<small>__ToldRelative__</small>\',
\'<small>__LastUpdatedRelative__</small>\',
\'<small>__TimeLeft__</small>\'';

my $mysearch = RT::SavedSearch->new($curruser);
($ret, $msg) = $mysearch->Save(Privacy => 'RT::User-' . $searchuser->Id,
                               Type => 'Ticket',
                               Name => 'owned by me',
                               SearchParams => {'Format' => $format,
                                                'Query' => "Owner = '" 
                                                    . $searchuser->Name 
                                                    . "'"});
ok($ret, "mysearch was created");


my $groupsearch = RT::SavedSearch->new($curruser);
($ret, $msg) = $groupsearch->Save(Privacy => 'RT::Group-' . $ingroup->Id,
                                  Type => 'Ticket',
                                  Name => 'search queue',
                                  SearchParams => {'Format' => $format,
                                                   'Query' => "Queue = '"
                                                       . $queue->Name . "'"});
ok($ret, "groupsearch was created");

my $othersearch = RT::SavedSearch->new($curruser);
($ret, $msg) = $othersearch->Save(Privacy => 'RT::Group-' . $outgroup->Id,
                                  Type => 'Ticket',
                                  Name => 'searchuser requested',
                                  SearchParams => {'Format' => $format,
                                                   'Query' => 
                                                       "Requestor.Name LIKE 'search'"});
ok(!$ret, "othersearch NOT created");
like($msg, qr/Failed to load object for/, "...for the right reason");

$othersearch = RT::SavedSearch->new(RT->SystemUser);
($ret, $msg) = $othersearch->Save(Privacy => 'RT::Group-' . $outgroup->Id,
                                  Type => 'Ticket',
                                  Name => 'searchuser requested',
                                  SearchParams => {'Format' => $format,
                                                   'Query' => 
                                                       "Requestor.Name LIKE 'search'"});
ok($ret, "othersearch created by systemuser");

# Now try to load some searches.

# This should work.
my $loadedsearch1 = RT::SavedSearch->new($curruser);
$loadedsearch1->Load('RT::User-'.$curruser->Id, $mysearch->Id);
is($loadedsearch1->Id, $mysearch->Id, "Loaded mysearch");
like($loadedsearch1->GetParameter('Query'), qr/Owner/, 
     "Retrieved query of mysearch");
# Check through the other accessor methods.
is($loadedsearch1->Privacy, 'RT::User-' . $curruser->Id,
   "Privacy of mysearch correct");
is($loadedsearch1->Name, 'owned by me', "Name of mysearch correct");
is($loadedsearch1->Type, 'Ticket', "Type of mysearch correct");

# See if it can be used to search for tickets.
my $tickets = RT::Tickets->new($curruser);
$tickets->FromSQL($loadedsearch1->GetParameter('Query'));
is($tickets->Count, 1, "Found a ticket");

diag 'RT::SavedSearch->Load must bind the container to the id';
{
    my $victim = RT::Test->load_or_create_user( Name => 'victim' );
    ok( $victim->PrincipalObj->GrantRight( Object => RT->System, Right => $_ ), "granted victim $_" )
        for qw/ModifySelf CreateSavedSearch LoadSavedSearch/;

    my ( $dashboard_id, $dashboard_msg ) = $victim->AddAttribute(
        Name        => 'Dashboard',
        Description => 'Victim dashboard',
        Content     => { Panes => { body => [] } },
    );
    ok( $dashboard_id, "created victim Dashboard attribute: $dashboard_msg" );

    my $victim_search = RT::SavedSearch->new( RT::CurrentUser->new($victim) );
    ( $ret, $msg ) = $victim_search->Save(
        Privacy      => 'RT::User-' . $victim->Id,
        Name         => 'Victim search',
        Type         => 'Ticket',
        SearchParams => { Query => "Subject LIKE 'CONFIDENTIAL-MERGER'" },
    );
    ok( $ret, "victim saved a private search: $msg" );

    my ( $encrypt_id, $encrypt_msg ) = $queue->AddAttribute( Name => 'Encrypt', Content => 1 );
    ok( $encrypt_id, "created queue Encrypt attribute: $encrypt_msg" );

    # Anyone may name RT::System as their container, so only the name check guards its attributes
    my ($system_dashboard) = RT::System->new( RT->SystemUser )->Attributes->Named('Dashboard');
    ok( $system_dashboard && $system_dashboard->Id, 'found the system Dashboard attribute' );

    my $privacy = 'RT::User-' . $curruser->Id;
    my @logged;
    {
        local $SIG{__WARN__} = sub { push @logged, @_ };

        {
            my $search = RT::SavedSearch->new($curruser);
            my ( $ok, $msg ) = $search->Load( $privacy, $dashboard_id );
            ok( !$ok, "own container plus victim Dashboard id is refused: $msg" );
            is( $search->Id, 0, 'nothing is left loaded on the object' );
        }

        {
            my $search = RT::SavedSearch->new($curruser);
            my ( $ok, $msg ) = $search->Load( $privacy, $victim_search->Id );
            ok( !$ok, "own container plus victim search id is refused: $msg" );
            is( $search->Id, 0, 'nothing is left loaded on the object' );
        }

        {
            my $search = RT::SavedSearch->new($curruser);
            my ( $ok, $msg ) = $search->Load( $privacy, $encrypt_id );
            ok( !$ok, "own container plus queue Encrypt id is refused: $msg" );
        }

        {
            my $search = RT::SavedSearch->new($curruser);
            my ( $ok, $msg ) = $search->LoadById($dashboard_id);
            ok( !$ok, "LoadById on a Dashboard attribute is refused: $msg" );
        }

        {
            my $search = RT::SavedSearch->new($curruser);
            my ( $ok, $msg ) = $search->Load( 'RT::System-1', $system_dashboard->Id );
            ok( !$ok, "the system Dashboard attribute is not a saved search: $msg" );
            is( $search->Id, 0, 'nothing is left loaded on the object' );
        }
    }

    my $attr = RT::Attribute->new( RT->SystemUser );
    $attr->Load($dashboard_id);
    is( $attr->Name,        'Dashboard',        'victim Dashboard still named Dashboard' );
    is( $attr->Description, 'Victim dashboard', 'victim Dashboard description unchanged' );
    is( $attr->ObjectId,    $victim->Id,        'victim Dashboard still owned by the victim' );

    ok( scalar @logged, 'the refusals were logged' );
    is( scalar( grep { !/is not stored on object|tried to load container user|Could not load object/ } @logged ),
        0, 'nothing was logged except the expected refusals' );
}

my $loadedsearch3 = RT::SavedSearch->new($curruser);
$loadedsearch3->Load('RT::Group-'.$ingroup->Id, $groupsearch->Id);
is($loadedsearch3->Id, $groupsearch->Id, "Loaded groupsearch");
like($loadedsearch3->GetParameter('Query'), qr/Queue/,
     "Retrieved query of groupsearch");
# Can it get tickets?
$tickets = RT::Tickets->new($curruser);
$tickets->FromSQL($loadedsearch3->GetParameter('Query'));
is($tickets->Count, 1, "Found a ticket");

# This should fail -- no permission.
my $loadedsearch4 = RT::SavedSearch->new($curruser);

warning_like {
    $loadedsearch4->Load($othersearch->Privacy, $othersearch->Id);
} qr/Could not load object RT::Group-\d+ when loading search/;

isnt($loadedsearch4->Id, $othersearch->Id, "Did not load othersearch");

# Try to update an existing search.
$loadedsearch1->Update( SearchParams => {'Format' => $format,
                        'Query' => "Queue = '" . $queue->Name . "'" } );
like($loadedsearch1->GetParameter('Query'), qr/Queue/,
     "Updated mysearch parameter");
is($loadedsearch1->Type, 'Ticket', "mysearch is still for tickets");
is($loadedsearch1->Privacy, 'RT::User-'.$curruser->Id,
   "mysearch still belongs to searchuser");
like($mysearch->GetParameter('Query'), qr/Queue/, "other mysearch object updated");


## Right ho.  Test the pseudo-collection object.

my $genericsearch = RT::SavedSearch->new($curruser);
$genericsearch->Save(Name => 'generic search',
                     Type => 'all',
                     SearchParams => {'Query' => "Queue = 'General'"});

my $ticketsearches = RT::SavedSearches->new($curruser);
$ticketsearches->LimitToPrivacy('RT::User-'.$curruser->Id, 'Ticket');
is($ticketsearches->Count, 1, "Found searchuser's ticket searches");

my $allsearches = RT::SavedSearches->new($curruser);
$allsearches->LimitToPrivacy('RT::User-'.$curruser->Id);
is($allsearches->Count, 2, "Found all searchuser's searches");

# Delete a search.
($ret, $msg) = $genericsearch->Delete;
ok($ret, "Deleted genericsearch");
$allsearches->LimitToPrivacy('RT::User-'.$curruser->Id);
is($allsearches->Count, 1, "Found all searchuser's searches after deletion");

diag 'Privacy names the object that was resolved, not the string that was passed';

# Only the first two fields of a privacy are looked at, so this one saves to the user
my $junk = 'RT::User-' . $curruser->Id . '-junk';

{
    my $search = RT::SavedSearch->new($curruser);
    my ( $ok, $msg ) = $search->Save(
        Privacy      => $junk,
        Name         => 'Junk privacy API',
        Type         => 'Ticket',
        SearchParams => { Query => 'id>8' },
    );
    ok( $ok, "saved with a trailing-junk privacy: $msg" );
    is( $search->Privacy, 'RT::User-' . $curruser->Id, 'Save canonicalizes the privacy' );

    my $reload = RT::SavedSearch->new($curruser);
    ok( $reload->Load( $junk, $search->Id ), 'loaded it back with the same privacy' );
    is( $reload->Privacy, 'RT::User-' . $curruser->Id, 'Load canonicalizes the privacy' );
}

diag 'A privacy that names nothing is refused rather than half resolved';

# Only a SuperUser may name a container other than their own, so only they reach the branch
# that hands back an object that never loaded.
for my $privacy ( 'RT::User-99999', 'RT::Group-99999' ) {
    my $existing = RT::Attributes->new( RT->SystemUser );
    $existing->Limit( FIELD => 'Name', VALUE => 'SavedSearch' );
    my $count = $existing->Count;

    my @warned;
    local $SIG{__WARN__} = sub { push @warned, @_ };

    my $search = RT::SavedSearch->new( RT::CurrentUser->new( RT->SystemUser ) );
    my ( $ok, $msg ) = $search->Save(
        Privacy      => $privacy,
        Name         => "Orphan $privacy",
        Type         => 'Ticket',
        SearchParams => { Query => 'id>9' },
    );
    ok( !$ok, "saving to $privacy is refused: $msg" );

    my $after = RT::Attributes->new( RT->SystemUser );
    $after->Limit( FIELD => 'Name', VALUE => 'SavedSearch' );
    is( $after->Count, $count, "no search was stored under $privacy" );

    my $load = RT::SavedSearch->new( RT::CurrentUser->new( RT->SystemUser ) );
    ( $ok, $msg ) = $load->Load( $privacy, $mysearch->Id );
    ok( !$ok, "loading from $privacy is refused: $msg" );

    is_deeply( [ grep {/uninitialized/} @warned ], [], "$privacy was not resolved far enough to warn" );
}

done_testing();
