use strict;
use warnings;

use RT::Test tests => undef;
use URI::Escape;

my ( $baseurl, $m ) = RT::Test->started_ok;
ok $m->login, 'logged in as root';

my $group_name = 'test group';
my $group_id;

diag( 'Group Summary access and ticket creation' );
{
    $m->follow_link( id => 'admin-groups-create');

    $m->submit_form(
        form_name => 'ModifyGroup',
        fields => {
            Name => $group_name,
        },
    );
    $m->content_contains( 'Group created', 'created group successfully' );

    $group_id = $m->form_name( 'ModifyGroup' )->value( 'id' );
    ok( $group_id, "Found id of the group in the form, #$group_id" );

    $m->follow_link_ok({ id => 'page-summary', url_regex => qr|/Group/Summary\.html\?id=$group_id$| },
                         'Followed Group Summary link');

    $m->submit_form_ok({ form_name => 'CreateTicket' },
                         "Submitted form to create ticket with group $group_id as Cc" );
    like( $m->uri, qr{/Ticket/Create\.html\?AddGroupCc=$group_id&Queue=1$},
          "now on /Ticket/Create\.html with param AddGroupCc=$group_id" );

    my $subject = 'test AddGroupCc ticket';
    $m->submit_form_ok({
        form_name => 'TicketCreate',
        fields => {
            Subject => $subject,
        },
        button => 'SubmitTicket'
    }, 'Submitted form to create ticket with group cc');
    like( $m->uri, qr{/Ticket/Display\.html\?id}, "now on /Ticket/Display\.html" );

    $m->get( "/Group/Summary.html?id=$group_id" );
    $m->content_contains( $subject, 'Group Cc ticket was found on Group Summary page' );
}

diag( 'Markup in the group names of the group summary links' );
{
    my $payload = RT::Test->xss_payload;

    my $group = RT::Group->new( RT->SystemUser );
    my ( $ok, $msg ) = $group->CreateUserDefinedGroup( Name => $payload );
    ok( $ok, "created a group named with markup: $msg" );

    my $plain = RT::Group->new( RT->SystemUser );
    ( $ok, $msg ) = $plain->CreateUserDefinedGroup( Name => 'Plain & Simple' );
    ok( $ok, "created a group named with an ampersand: $msg" );

    my $ticket = RT::Test->create_ticket( Queue => 'General', Subject => 'group watcher markup' );
    ok( $ticket->id, 'created ticket #' . $ticket->id );

    ( $ok, $msg ) = $ticket->AddWatcher( Type => 'Cc', PrincipalId => $group->PrincipalId );
    ok( $ok, "added the group with markup as Cc: $msg" );

    ( $ok, $msg ) = $ticket->AddWatcher( Type => 'AdminCc', PrincipalId => $plain->PrincipalId );
    ok( $ok, "added the plain group as AdminCc: $msg" );

    my $href = RT->Config->Get('WebPath') . '/Group/Summary.html?id=' . $group->id;

    diag( 'ticket people panel' );
    $m->get_ok( '/Ticket/Display.html?id=' . $ticket->id );
    $m->no_injected_markup_ok('ticket people panel');
    $m->dom_text_is( qq{a[href="$href"]}, "Group: $payload", 'group name is rendered as text in its summary link' );
    like( $m->content, qr/Group: Plain &#38; Simple/, 'plain group name is escaped once' );
    unlike( $m->content, qr/Group: Plain &#38;#38; Simple/, 'plain group name is not double escaped' );

    diag( 'search result columns' );
    $m->get_ok( '/Search/Results.html?Query=id%3D' . $ticket->id . '&Format='
            . uri_escape(q{'id','Subject','Requestors','Cc','AdminCc'}) );
    $m->no_injected_markup_ok('search result columns');
    $m->dom_text_is( qq{a[href="$href"]}, "Group: $payload", 'group name is rendered as text in its summary link' );
    like( $m->content, qr/Group: Plain &#38; Simple/, 'plain group name is escaped once' );
}

ok( $m->logout(), 'Logged out' );

diag( 'Access Group Summary with non-root user' );
{
    my $tester = RT::Test->load_or_create_user( Name => 'staff1', Password => 'password' );
    ok( $m->login( $tester->Name, 'password' ), 'Logged in' );

    $m->get_ok( "/Group/Summary.html?id=$group_id" );
    $m->warning_like( qr/No permission to view group/, "Got permission denied warning without SeeGroup right" );

    ok( $tester->PrincipalObj->GrantRight( Right => 'SeeGroup', Object => $RT::System ), 'Grant SeeGroup' );

    $m->get_ok( "/Group/Summary.html?id=$group_id" );
    $m->no_warnings_ok( "No warning with SeeGroup right" );
}

done_testing();
