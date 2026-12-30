use strict;
use warnings;

use RT::Test nodata => 1, tests => undef;
use RT::Test::Web;
use Test::Warn;

use RT::Link;
my $link = RT::Link->new(RT->SystemUser);

ok (ref $link);
isa_ok( $link, 'RT::Link');
isa_ok( $link, 'RT::Base');
isa_ok( $link, 'RT::Record');
isa_ok( $link, 'DBIx::SearchBuilder::Record');

my $queue = RT::Test->load_or_create_queue(Name => 'General');
ok($queue->Id, "loaded the General queue");

my $parent = RT::Ticket->new(RT->SystemUser);
my ($pid, undef, $msg) = $parent->Create(
    Queue   => $queue->id,
    Subject => 'parent',
);
ok $pid, 'created a ticket #'. $pid or diag "error: $msg";

my $child = RT::Ticket->new(RT->SystemUser);
((my $cid), undef, $msg) = $child->Create(
    Queue   => $queue->id,
    Subject => 'child',
);
ok $cid, 'created a ticket #'. $cid or diag "error: $msg";

{
    my ($status, $msg);
    clean_links();

    ($status, $msg) = $parent->AddLink;
    ok(!$status, "didn't create a link: $msg");

    warning_like {
        ($status, $msg) = $parent->AddLink( Base => $parent->id );
    } qr/Can't link a ticket to itself/, "warned about linking a ticket to itself";
    ok(!$status, "didn't create a link: $msg");

    warning_like {
        ($status, $msg) = $parent->AddLink( Base => $parent->id, Type => 'HasMember' );
    } qr/Can't link a ticket to itself/, "warned about linking a ticket to itself";
    ok(!$status, "didn't create a link: $msg");
}

{
    clean_links();
    my ($status, $msg) = $parent->AddLink(
        Type => 'MemberOf', Base => $child->id,
    );
    ok($status, "created a link: $msg");

    my $children = $parent->Members;
    $children->RedoSearch; $children->GotoFirstItem;
    is $children->Count, 1, 'link is there';

    my $link = $children->First;
    ok $link->id, 'correct link';

    is $link->Type,        'MemberOf',  'type';
    is $link->LocalTarget, $parent->id, 'local target';
    is $link->LocalBase,   $child->id,  'local base';
    is $link->Target, 'fsck.com-rt://example.com/ticket/'. $parent->id, 'local target';
    is $link->Base,   'fsck.com-rt://example.com/ticket/'. $child->id,  'local base';

    isa_ok $link->TargetObj, 'RT::Ticket';
    is $link->TargetObj->id, $parent->id, 'correct ticket';

    isa_ok $link->TargetURI, 'RT::URI';
    is $link->TargetURI->Scheme, 'fsck.com-rt', 'correct scheme';
    is $link->TargetURI->URI,
        'fsck.com-rt://example.com/ticket/'. $parent->id,
        'correct URI'
    ;
    ok $link->TargetURI->IsLocal, 'local object';
    is $link->TargetURI->AsHREF,
        RT::Test::Web->rt_base_url .'Ticket/Display.html?id='. $parent->id,
        'correct href'
    ;

    isa_ok $link->BaseObj, 'RT::Ticket';
    is $link->BaseObj->id, $child->id, 'correct ticket';

    isa_ok $link->BaseURI, 'RT::URI';
    is $link->BaseURI->Scheme, 'fsck.com-rt', 'correct scheme';
    is $link->BaseURI->URI,
        'fsck.com-rt://example.com/ticket/'. $child->id,
        'correct URI'
    ;
    ok $link->BaseURI->IsLocal, 'local object';
    is $link->BaseURI->AsHREF,
        RT::Test::Web->rt_base_url .'Ticket/Display.html?id='. $child->id,
        'correct href'
    ;
}

{
    clean_links();
    my ($status, $msg) = $parent->AddLink(
        Type => 'MemberOf', Base => $child->URI,
    );
    ok($status, "created a link: $msg");

    my $children = $parent->Members;
    $children->RedoSearch; $children->GotoFirstItem;
    is $children->Count, 1, 'link is there';

    my $link = $children->First;
    ok $link->id, 'correct link';

    is $link->Type,        'MemberOf',  'type';
    is $link->LocalTarget, $parent->id, 'local target';
    is $link->LocalBase,   $child->id,  'local base';
    is $link->Target, 'fsck.com-rt://example.com/ticket/'. $parent->id, 'local target';
    is $link->Base,   'fsck.com-rt://example.com/ticket/'. $child->id,  'local base';

    isa_ok $link->TargetObj, 'RT::Ticket';
    is $link->TargetObj->id, $parent->id, 'correct ticket';

    isa_ok $link->TargetURI, 'RT::URI';
    is $link->TargetURI->Scheme, 'fsck.com-rt', 'correct scheme';
    is $link->TargetURI->URI,
        'fsck.com-rt://example.com/ticket/'. $parent->id,
        'correct URI'
    ;
    ok $link->TargetURI->IsLocal, 'local object';
    is $link->TargetURI->AsHREF,
        RT::Test::Web->rt_base_url .'Ticket/Display.html?id='. $parent->id,
        'correct href'
    ;

    isa_ok $link->BaseObj, 'RT::Ticket';
    is $link->BaseObj->id, $child->id, 'correct ticket';

    isa_ok $link->BaseURI, 'RT::URI';
    is $link->BaseURI->Scheme, 'fsck.com-rt', 'correct scheme';
    is $link->BaseURI->URI,
        'fsck.com-rt://example.com/ticket/'. $child->id,
        'correct URI'
    ;
    ok $link->BaseURI->IsLocal, 'local object';
    is $link->BaseURI->AsHREF,
        RT::Test::Web->rt_base_url .'Ticket/Display.html?id='. $child->id,
        'correct href'
    ;
}

{
    clean_links();
    my ($status, $msg) = $parent->AddLink(
        Type => 'MemberOf', Base => 't:'. $child->id,
    );
    ok($status, "created a link: $msg");

    my $children = $parent->Members;
    $children->RedoSearch; $children->GotoFirstItem;
    is $children->Count, 1, 'link is there';

    my $link = $children->First;
    ok $link->id, 'correct link';

    is $link->Type,        'MemberOf',  'type';
    is $link->LocalTarget, $parent->id, 'local target';
    is $link->LocalBase,   $child->id,  'local base';
    is $link->Target, 'fsck.com-rt://example.com/ticket/'. $parent->id, 'local target';
    is $link->Base,   'fsck.com-rt://example.com/ticket/'. $child->id,  'local base';

    isa_ok $link->TargetObj, 'RT::Ticket';
    is $link->TargetObj->id, $parent->id, 'correct ticket';

    isa_ok $link->TargetURI, 'RT::URI';
    is $link->TargetURI->Scheme, 'fsck.com-rt', 'correct scheme';
    is $link->TargetURI->URI,
        'fsck.com-rt://example.com/ticket/'. $parent->id,
        'correct URI'
    ;
    ok $link->TargetURI->IsLocal, 'local object';
    is $link->TargetURI->AsHREF,
        RT::Test::Web->rt_base_url .'Ticket/Display.html?id='. $parent->id,
        'correct href'
    ;

    isa_ok $link->BaseObj, 'RT::Ticket';
    is $link->BaseObj->id, $child->id, 'correct ticket';

    isa_ok $link->BaseURI, 'RT::URI';
    is $link->BaseURI->Scheme, 'fsck.com-rt', 'correct scheme';
    is $link->BaseURI->URI,
        'fsck.com-rt://example.com/ticket/'. $child->id,
        'correct URI'
    ;
    ok $link->BaseURI->IsLocal, 'local object';
    is $link->BaseURI->AsHREF,
        RT::Test::Web->rt_base_url .'Ticket/Display.html?id='. $child->id,
        'correct href'
    ;
}

{
    clean_links();
    $child->SetStatus('deleted');

    my ($status, $msg) = $parent->AddLink(
        Type => 'MemberOf', Base => $child->id,
    );
    ok(!$status, "can't link to deleted ticket: $msg");

    $child->SetStatus('new');
    ($status, $msg) = $parent->AddLink(
        Type => 'MemberOf', Base => $child->id,
    );
    ok($status, "created a link: $msg");

    $child->SetStatus('deleted');
    my $children = $parent->Members;
    $children->RedoSearch;

    my $total = 0;
    $total++ while $children->Next;
    is( $total, 0, 'Next skips deleted tickets' );

    is( @{ $children->ItemsArrayRef },
        0, 'ItemsArrayRef skips deleted tickets' );

    # back to active status
    $child->SetStatus('new');
}

diag 'Test methods that return all links recursively';
{
    my ($level1, $level2, $level3, $extra) = RT::Test->create_tickets( { },  map { { Subject => "Test $_" } } ( 1 .. 4 ) );
    ok( $level1->Id, "Got a new ticket Id " . $level1->Id );
    ok( $level2->Id, "Got a new ticket Id " . $level2->Id );
    ok( $level3->Id, "Got a new ticket Id " . $level3->Id );

    my ($status, $msg);
    # Links from 1 to 2
    ($status, $msg) = $level1->AddLink(
        Type => 'MemberOf', Base => 't:' . $level2->Id,
    );
    ok($status, "created a link: $msg");
    ($status, $msg) = $level1->AddLink(
        Type => 'DependsOn', Target => 't:' . $level2->Id,
    );
    ok($status, "created a link: $msg");
    ($status, $msg) = $level1->AddLink(
        Type => 'RefersTo', Target => 't:' . $level2->Id,
    );
    ok($status, "created a link: $msg");

    # Links from 2 to 3
    ($status, $msg) = $level2->AddLink(
        Type => 'MemberOf', Base => 't:' . $level3->Id,
    );
    ok($status, "created a link: $msg");
    ($status, $msg) = $level2->AddLink(
        Type => 'DependsOn', Target => 't:' . $level3->Id,
    );
    ok($status, "created a link: $msg");
    ($status, $msg) = $level2->AddLink(
        Type => 'RefersTo', Target => 't:' . $level3->Id,
    );
    ok($status, "created a link: $msg");

    foreach my $method ( qw(AllDependsOn AllMembers AllRefersTo) ) {
        my @linked = $level1->$method;
        is( scalar @linked, 2, "For level 1 ticket, found two links for $method");
    }

    foreach my $method ( qw(AllDependedOnBy AllMembersOf AllReferredToBy) ) {
        my @linked = $level3->$method;
        is( scalar @linked, 2, "For level 3 ticket, found two links for $method");
    }

    # Links from 1 to 2
    ($status, $msg) = $level2->AddLink(
        Type => 'MemberOf', Base => 't:' . $extra->Id,
    );
    ok($status, "created a link: $msg");
    ($status, $msg) = $level2->AddLink(
        Type => 'DependsOn', Target => 't:' . $extra->Id,
    );
    ok($status, "created a link: $msg");
    ($status, $msg) = $level2->AddLink(
        Type => 'RefersTo', Target => 't:' . $extra->Id,
    );
    ok($status, "created a link: $msg");

    foreach my $method ( qw(AllDependsOn AllMembers AllRefersTo) ) {
        my @linked = $level1->$method;
        is( scalar @linked, 3, "For level 1 ticket, now three links for $method");
    }

}

{
    my ($status, $msg) = $child->SetStatus('resolved');
    ok($status, "resolved the child: $msg");

    my ($active, $inactive) = RT::Links->SortByActivityType($child, $parent);
    is_deeply([map { $_->id } @$active],   [$parent->id], 'parent is active');
    is_deeply([map { $_->id } @$inactive], [$child->id],  'child is inactive');
}

{
    diag "Link listings leave out reminders, deleted tickets and records the user can't see";

    my $ticket   = RT::Test->create_ticket( Queue => 'General', Subject => 'listing ticket' );
    my $reminder = RT::Test->create_ticket( Queue => 'General', Subject => 'listing reminder', Type => 'reminder' );
    ok( $reminder->AddLink( Type => 'RefersTo', Target => $ticket->id ), 'the reminder refers to the ticket' );

    my $count = sub {
        my $user = shift || RT->SystemUser;
        my $object = RT::Ticket->new($user);
        $object->Load( $ticket->id );
        return RT::Links->LinkListingCount( CurrentUser => $user, Object => $object );
    };
    is( $ticket->ReferredToBy->Count, 1, 'the reminder link is in the raw links' );
    is( $count->(), 0, 'a reminder is not counted' );

    my $referrer = RT::Test->create_ticket( Queue => 'General', Subject => 'listing referrer' );
    ok( $referrer->AddLink( Type => 'RefersTo', Target => $ticket->id ), 'another ticket refers to the ticket' );
    my $listing = RT::Links->FilterLinkListing(
        CurrentUser      => RT->SystemUser,
        Class            => 'RT::Ticket',
        Ids              => [ $reminder->id, $referrer->id ],
        RelationshipType => 'ReferredToBy',
    );
    is_deeply( [ map { $_->id } @{ $listing->ItemsArrayRef } ], [ $referrer->id ], 'ReferredToBy listing leaves out the reminder' );
    is( $count->(), 1, 'a referring ticket is counted' );

    ok( $ticket->AddLink( Type => 'RefersTo', Target => 'https://example.com/listing' ), 'linked a URL' );
    is( $count->(), 2, 'a URL is counted' );

    my $deleted = RT::Test->create_ticket( Queue => 'General', Subject => 'listing deleted' );
    ok( $ticket->AddLink( Type => 'DependsOn', Target => $deleted->id ), 'linked a ticket to delete' );
    is( $count->(), 3, 'the dependency is counted' );
    my ( $ok, $msg ) = $deleted->SetStatus('deleted');
    ok( $ok, "deleted the dependency: $msg" );
    is( $count->(), 2, 'a deleted ticket is not counted' );

    my $hidden_queue = RT::Test->load_or_create_queue( Name => 'Listing hidden' );
    my $hidden = RT::Test->create_ticket( Queue => $hidden_queue->id, Subject => 'listing hidden' );
    ok( $ticket->AddLink( Type => 'DependsOn', Target => $hidden->id ), 'linked a ticket in another queue' );
    my $viewer = RT::Test->load_or_create_user( Name => 'listing-viewer' );
    ok( RT::Test->add_rights( { Principal => $viewer, Right => [qw(ShowTicket SeeQueue)], Object => $queue } ),
        'viewer can see General only' );
    is( $count->(), 3, 'the other queue ticket is counted for the system user' );
    is( $count->( RT::CurrentUser->new($viewer) ), 2, 'a ticket the viewer cannot see is not counted for the viewer' );

    my $class = RT::Class->new( RT->SystemUser );
    ( $ok, $msg ) = $class->Create( Name => 'Listing hidden articles' );
    ok( $ok, "created article class: $msg" );
    my $article = RT::Article->new( RT->SystemUser );
    ( $ok, $msg ) = $article->Create( Class => $class->id, Name => 'listing hidden article' );
    ok( $ok, "created article: $msg" );
    ok( $ticket->AddLink( Type => 'RefersTo', Target => $article->URI ), 'linked an article' );
    is( $count->(), 4, 'the article is counted for the system user' );
    is( $count->( RT::CurrentUser->new($viewer) ), 2, 'an article the viewer cannot see is not counted for the viewer' );
}

{
    diag "Link listings put active tickets ahead of inactive ones";

    my $resolved = RT::Test->create_ticket( Queue => 'General', Subject => 'listing resolved', Status => 'resolved' );
    my $open     = RT::Test->create_ticket( Queue => 'General', Subject => 'listing open' );
    my $listing  = RT::Links->FilterLinkListing(
        CurrentUser      => RT->SystemUser,
        Class            => 'RT::Ticket',
        Ids              => [ $resolved->id, $open->id ],
        RelationshipType => 'DependsOn',
    );
    # Iterate with Next, as CollectionList does: RT::Tickets caches ItemsArrayRef from before the reorder.
    my @ids;
    while ( my $ticket = $listing->Next ) {
        push @ids, $ticket->id;
    }
    is_deeply( \@ids, [ $open->id, $resolved->id ], 'the open ticket comes first' );

    my $requestor = RT::Test->load_or_create_user( Name => 'listing-requestor' );
    ok( RT::Test->add_rights( { Principal => 'Requestor', Right => ['ShowTicket'], Object => $queue } ),
        'requestors can see General tickets' );
    for my $ticket ( $resolved, $open ) {
        my ( $ok, $msg ) = $ticket->AddWatcher( Type => 'Requestor', PrincipalId => $requestor->id );
        ok( $ok, "added the requestor: $msg" );
    }
    $listing = RT::Links->FilterLinkListing(
        CurrentUser      => RT::CurrentUser->new($requestor),
        Class            => 'RT::Ticket',
        Ids              => [ $resolved->id, $open->id ],
        RelationshipType => 'DependsOn',
    );
    @ids = ();
    while ( my $ticket = $listing->Next ) {
        push @ids, $ticket->id;
    }
    is_deeply( \@ids, [ $open->id, $resolved->id ], 'the open ticket comes first for a requestor' );
}

{
    diag "The edit format adds the delete column to every row";

    # Columns as /Elements/CollectionAsTable/ParseFormat returns them, with
    # only the keys the method reads.
    my $column  = sub { { original_string => $_[0] } };
    my $newline = sub { { original_string => $_[0], title => 'NEWLINE' } };

    is( RT::Links->LinkListingEditFormat( $column->("'__id__'"), $column->("'__Subject__'") ),
        "'__DeleteLinkCheckBox__', '__id__', '__Subject__'",
        'a one-row format gets the column in front'
      );
    is( RT::Links->LinkListingEditFormat(
            $column->("'__id__'"), $newline->(q{"__NEWLINE__"}),
            $column->('Status'),   $newline->('NEWLINE'),
            $column->('Owner')
        ),
        q{'__DeleteLinkCheckBox__', '__id__', "__NEWLINE__", '__NBSP__', Status, NEWLINE, '__NBSP__', Owner},
        'each later row starts with an empty column, and columns keep their original text'
      );
}

{
    diag "Link listing formats come from the ticket's queue, then Default";

    my %orig     = %{ RT->Config->Get('LinksFormat') };
    my $defaults = $orig{Default};
    RT->Config->Set(
        LinksFormat => %orig,
        General     => { 'RT::Ticket' => "'__id__', '__QueueName__'" },
        'Listing hidden' => "'__id__'",    # not a hash, so ignored
    );

    my $format = sub { scalar RT::Links->LinkListingFormat(@_) };
    my $general = RT::Test->create_ticket( Queue => 'General', Subject => 'format general' );
    my $other   = RT::Test->create_ticket( Queue => 'Listing hidden', Subject => 'format other' );

    is( $format->( Object => $general, Class => 'RT::Ticket' ), "'__id__', '__QueueName__'", 'a queue entry sets its format' );
    is( $format->( Object => $general, Class => 'RT::Asset' ), $defaults->{'RT::Asset'},
        'a class the queue entry leaves out falls back to Default' );
    is( $format->( Object => $other, Class => 'RT::Ticket' ), $defaults->{'RT::Ticket'}, 'an entry that is not a hash is skipped' );
    is( $format->( Class => 'RT::Ticket' ), $defaults->{'RT::Ticket'}, 'no object uses Default' );

    my $catalog = RT::Catalog->new( RT->SystemUser );
    my ( $ok, $msg ) = $catalog->Create( Name => 'Listing formats' );
    ok( $ok, "created a catalog: $msg" );
    my $asset = RT::Asset->new( RT->SystemUser );
    ( $ok, $msg ) = $asset->Create( Name => 'format asset', Catalog => $catalog->id );
    ok( $ok, "created an asset: $msg" );
    is( $format->( Object => $asset, Class => 'RT::Ticket' ), $defaults->{'RT::Ticket'}, 'an asset uses Default' );

    is( $format->( Object => $general, Class => 'RT::Nothing' ), undef, 'a class with no format returns undef' );

    is_deeply( [ RT::Links->LinkListingFormat( Object => $general, Class => 'RT::Ticket' ) ],
        [ "'__id__', '__QueueName__'", $queue->id ], 'list context also names the queue entry by id' );
    is( ( RT::Links->LinkListingFormat( Object => $general, Class => 'RT::Asset' ) )[1], 'Default',
        'a fallback names Default' );
    is_deeply( [ RT::Links->LinkListingFormat( Object => $general, Class => 'RT::Nothing' ) ], [],
        'list context returns nothing for a class with no format' );

    my $no_see_queue = RT::Test->load_or_create_user( Name => 'format-viewer' );
    ok( RT::Test->add_rights( { Principal => $no_see_queue, Right => ['ShowTicket'], Object => $queue } ),
        'viewer can see General tickets but not the queue' );
    my $as_viewer = RT::Ticket->new( RT::CurrentUser->new($no_see_queue) );
    $as_viewer->Load( $general->id );
    ok( $as_viewer->id, 'the viewer loads the ticket' );
    is_deeply( [ RT::Links->LinkListingFormat( Object => $as_viewer, Class => 'RT::Ticket' ) ],
        [ "'__id__', '__QueueName__'", $queue->id ], 'without SeeQueue the queue entry is still named by id' );

    RT->Config->Set( LinksFormat => %orig );
}

{
    diag "Link messages name local non-ticket objects by type and id";
    clean_links();

    my $catalog = RT::Catalog->new( RT->SystemUser );
    my ( $ok, $msg ) = $catalog->Create( Name => 'Link messages' );
    ok( $ok, "created a catalog: $msg" );
    my $asset = RT::Asset->new( RT->SystemUser );
    ( $ok, $msg ) = $asset->Create( Name => 'LT-057', Catalog => $catalog->id );
    ok( $ok, "created an asset: $msg" );
    my $user = RT::Test->load_or_create_user( Name => 'link-message-user' );

    my ( $status, $text ) = $parent->AddLink( Type => 'RefersTo', Base => 'asset:' . $asset->id );
    ok( $status, 'linked an asset' );
    is( $text, 'Asset ' . $asset->id . ' refers to Ticket ' . $parent->id . '.', 'add message names the asset' );

    ( $status, $text ) = $parent->AddLink( Type => 'RefersTo', Target => 'user:' . $user->id );
    ok( $status, 'linked a user' );
    is( $text, 'Ticket ' . $parent->id . ' refers to User ' . $user->id . '.', 'add message names the user' );

    ( $status, $text ) = $parent->DeleteLink( Type => 'RefersTo', Base => 'asset:' . $asset->id );
    ok( $status, 'removed the asset link' );
    is( $text, 'Asset ' . $asset->id . ' no longer refers to Ticket ' . $parent->id . '.', 'delete message names the asset' );

    ( $status, $text ) = $parent->AddLink( Type => 'RefersTo', Target => 'https://example.com/doc' );
    ok( $status, 'linked an external URL' );
    is( $text, 'Ticket ' . $parent->id . ' refers to URI https://example.com/doc.', 'external links keep the URI' );

    clean_links();
}

diag "schemes RT keeps for itself are refused from caller-supplied input";

{
    clean_links();

    my $attribute = RT::Attribute->new( RT->SystemUser );
    my ( $aid, $amsg ) = $attribute->Create(
        Name    => 'Dashboard',
        Object  => RT->System,
        Content => {},
    );
    ok( $aid, "created an attribute to aim at: $amsg" );

    my $other_attribute = RT::Attribute->new( RT->SystemUser );
    my ( $other_aid, $other_amsg ) = $other_attribute->Create(
        Name    => 'SavedSearch',
        Object  => RT->System,
        Content => {},
    );
    ok( $other_aid, "created a second attribute: $other_amsg" );

    my $catalog = RT::Catalog->new( RT->SystemUser );
    my ( $catalog_id, $catalog_msg ) = $catalog->Create( Name => 'General assets' );
    ok( $catalog_id, "created a catalog: $catalog_msg" );

    my $asset = RT::Asset->new( RT->SystemUser );
    my ( $asset_id, $asset_msg ) = $asset->Create( Catalog => $catalog->id, Name => 'an asset' );
    ok( $asset_id, "created an asset: $asset_msg" );

    my $class = RT::Class->new( RT->SystemUser );
    my ( $class_id, $class_msg ) = $class->Create( Name => 'Links' );
    ok( $class_id, "created an article class: $class_msg" );

    my $article = RT::Article->new( RT->SystemUser );
    my ( $article_id, $article_msg ) = $article->Create( Class => $class->id, Name => 'an article' );
    ok( $article_id, "created an article: $article_msg" );

    my $group = RT::Group->new( RT->SystemUser );
    my ( $group_id, $group_msg ) = $group->CreateUserDefinedGroup( Name => 'linkable' );
    ok( $group_id, "created a group: $group_msg" );

    my %record = (
        ticket  => $parent,
        asset   => $asset,
        article => $article,
        group   => $group,
        queue   => $queue,
    );

    for my $label ( sort keys %record ) {
        my $record = $record{$label};

        for my $end (qw/Target Base/) {
            my ( $status, $msg ) = $record->AddLink(
                Type => 'RefersTo',
                $end => "attribute:$aid",
            );
            ok( !$status, "$label refused an attribute: URI as $end: $msg" );
            like( $msg, qr/Can't link to/, "$label gave the expected message for $end" );
        }

        # a refused URI is stored verbatim rather than canonicalized, so match
        # on the scheme in either direction
        is( scalar links_using_scheme('attribute'), 0, "$label stored no attribute link" );
    }

    diag "a caller that builds the URI itself can opt in";

    my ( $allowed, $allowed_msg ) = $parent->AddLink(
        Type          => 'RefersTo',
        Target        => "attribute:$aid",
        AllowInternal => 1,
    );
    ok( $allowed, "AllowInternal creates the link: $allowed_msg" );
    is( scalar links_using_scheme('attribute'), 1, 'the link is stored' );

    ( $allowed, $allowed_msg ) = $parent->DeleteLink( Type => 'RefersTo', Target => "attribute:$aid" );
    ok( $allowed, "and it can be deleted again: $allowed_msg" );

    diag "RT's own links are unaffected, and older ones can still be removed";

    my $internal = RT::Link->new( RT->SystemUser );
    my ( $link_id, $link_msg ) = $internal->Create(
        Type   => 'DependsOn',
        Base   => "attribute:$aid",
        Target => "attribute:$other_aid",
    );
    ok( $link_id, "RT still creates attribute links internally: $link_msg" );

    my $legacy = RT::Link->new( RT->SystemUser );
    my ($legacy_id) = $legacy->Create( Type => 'RefersTo', Base => $parent->URI, Target => "attribute:$aid" );
    ok( $legacy_id, 'created a link predating the check' );

    my ( $status, $msg ) = $parent->DeleteLink( Type => 'RefersTo', Target => "attribute:$aid" );
    ok( $status, "the older link can still be deleted: $msg" );

    $legacy->Load($legacy_id);
    ok( !$legacy->id, 'the older link is gone' );

    $internal->Load($link_id);
    ok( $internal->id, "RT's own link is untouched" );

    diag "the schemes meant for links still work";

    for my $uri ( "t:$cid", "asset:$asset_id", "group:$group_id", 'http://example.com/thing' ) {
        ( $status, $msg ) = $parent->AddLink( Type => 'RefersTo', Target => $uri );
        ok( $status, "a ticket links to $uri: $msg" );
    }

    ( $status, $msg ) = $parent->AddLink( Type => 'RefersTo', Target => "a:$article_id" );
    ok( $status, "a ticket links to a:$article_id: $msg" );

    clean_links();
}

sub links_using_scheme {
    my $scheme = shift;
    my $links  = RT::Links->new( RT->SystemUser );
    $links->UnLimit;
    return grep { $_->Base =~ /^\Q$scheme\E:/ || $_->Target =~ /^\Q$scheme\E:/ } @{ $links->ItemsArrayRef };
}

sub clean_links {
    my $links = RT::Links->new( RT->SystemUser );
    $links->UnLimit;
    while ( my $link = $links->Next ) {
        my ($status, $msg) = $link->Delete;
        $RT::Logger->error("Couldn't delete a link: $msg")
            unless $status;
    }
}

done_testing;
