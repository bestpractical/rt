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
