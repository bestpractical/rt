use strict;
use warnings;
use RT::Test::REST2 tests => undef;
use Test::Deep;
use MIME::Base64;

use Encode qw(decode encode);
use JSON ();
use URI::Escape qw(uri_escape);

# Test using integer priorities
RT->Config->Set(EnablePriorityAsString => 0);

# Include TotalTimeWorked in response data
RT->Config->Set(DisplayTotalTimeWorked => 1);
my $mech = RT::Test::REST2->mech;

my $auth = RT::Test::REST2->authorization_header;
my $rest_base_path = '/REST/2.0';
my $user = RT::Test::REST2->user;

# Empty DB
{
    my $res = $mech->get("$rest_base_path/tickets?query=id>0",
        'Authorization' => $auth,
    );
    is($res->code, 200);
    is($mech->json_response->{count}, 0);
}

# Missing Queue
{
    my $res = $mech->post_json("$rest_base_path/ticket",
        {
            Subject => 'Ticket creation using REST',
        },
        'Authorization' => $auth,
    );
    is($res->code, 400);
    is($mech->json_response->{message}, 'Could not create ticket. Queue not set');
}

# Ticket Creation
my ($ticket_url, $ticket_id);
{
    my $payload = {
        Subject => 'Ticket creation using REST',
        Queue   => 'General',
        Content => 'Testing ticket creation using REST API.',
        TimeWorked => 5,
        Description => '<p>Testing</p>',
    };

    # Rights Test - No CreateTicket
    my $res = $mech->post_json("$rest_base_path/ticket",
        $payload,
        'Authorization' => $auth,
    );
    is($res->code, 403);

    # Rights Test - With CreateTicket
    $user->PrincipalObj->GrantRight( Right => 'CreateTicket' );
    $res = $mech->post_json("$rest_base_path/ticket",
        $payload,
        'Authorization' => $auth,
    );
    is($res->code, 201);
    ok($ticket_url = $res->header('location'));
    ok(($ticket_id) = $ticket_url =~ qr[/ticket/(\d+)]);
}

# Ticket Display
{
    # Rights Test - No ShowTicket
    my $res = $mech->get($ticket_url,
        'Authorization' => $auth,
    );
    is($res->code, 403);
}

# Rights Test - With ShowTicket
{
    $user->PrincipalObj->GrantRight( Right => 'ShowTicket' );

    my $res = $mech->get($ticket_url,
        'Authorization' => $auth,
    );
    is($res->code, 200);

    my $content = $mech->json_response;
    is($content->{id}, $ticket_id);
    is($content->{Type}, 'ticket');
    is($content->{Status}, 'new');
    is($content->{Subject}, 'Ticket creation using REST');
    is($content->{TimeWorked}, 5);
    is($content->{TotalTimeWorked}, 5);
    is($content->{Description}, '<p>Testing</p>');

    ok(exists $content->{$_}, "Found $_") for qw(AdminCc TimeEstimated Started Cc
                                     LastUpdated Resolved
                                     Created Due Priority EffectiveId);

    my $links = $content->{_hyperlinks};
    is(scalar @$links, 2);

    is($links->[0]{ref}, 'self');
    is($links->[0]{id}, 1);
    is($links->[0]{type}, 'ticket');
    like($links->[0]{_url}, qr[$rest_base_path/ticket/$ticket_id$]);

    is($links->[1]{ref}, 'history');
    like($links->[1]{_url}, qr[$rest_base_path/ticket/$ticket_id/history$]);

    my $queue = $content->{Queue};
    is($queue->{id}, 1);
    is($queue->{type}, 'queue');
    like($queue->{_url}, qr{$rest_base_path/queue/1$});
    ok(!exists $queue->{Name}, 'queue name is absent');
    ok(!exists $queue->{Lifecycle}, 'queue lifecycle is absent');

    my $owner = $content->{Owner};
    is($owner->{id}, 'Nobody');
    is($owner->{type}, 'user');
    like($owner->{_url}, qr{$rest_base_path/user/Nobody$});

    my $creator = $content->{Creator};
    is($creator->{id}, 'test');
    is($creator->{type}, 'user');
    like($creator->{_url}, qr{$rest_base_path/user/test$});

    my $updated_by = $content->{LastUpdatedBy};
    is($updated_by->{id}, 'test');
    is($updated_by->{type}, 'user');
    like($updated_by->{_url}, qr{$rest_base_path/user/test$});
}

# Ticket display with additional fields
{
    my $res = $mech->get($ticket_url . '?fields[Queue]=Name,Lifecycle',
        'Authorization' => $auth,
    );
    is($res->code, 200);

    my $content = $mech->json_response;
    is($content->{id}, $ticket_id);

    my $queue = $content->{Queue};
    is($queue->{id},   1);
    is($queue->{type}, 'queue');
    like($queue->{_url}, qr{$rest_base_path/queue/1$});
    is($queue->{Name},      '', 'empty queue name');
    is($queue->{Lifecycle}, '', 'empty queue lifecycle');

    $user->PrincipalObj->GrantRight(Right => 'SeeQueue');

    $res = $mech->get($ticket_url . '?fields[Queue]=Name,Lifecycle',
        'Authorization' => $auth,);
    is($res->code, 200);

    $content = $mech->json_response;
    is($content->{id}, $ticket_id);

    $queue = $content->{Queue};
    is($queue->{id},   1);
    is($queue->{type}, 'queue');
    like($queue->{_url}, qr{$rest_base_path/queue/1$});
    is($queue->{Name},      'General', 'queue name');
    is($queue->{Lifecycle}, 'default', 'queue lifecycle');

    $user->PrincipalObj->RevokeRight(Right => 'SeeQueue');
}

# Ticket Create Attachment created correctly
{
    my $ticket = RT::Ticket->new($user);
    $ticket->Load($ticket_id);
    my $transaction_id = $ticket->Transactions->Last->id;
    my $attachments = $ticket->Attachments->ItemsArrayRef;

    # 1 attachment
    is(scalar(@$attachments), 1);

    is($attachments->[0]->Parent, 0);
    is($attachments->[0]->Subject, 'Ticket creation using REST');
    ok(!$attachments->[0]->Filename);
    is($attachments->[0]->ContentType, 'text/plain');
}

# Ticket Search
{
    my $res = $mech->get("$rest_base_path/tickets?query=id>0",
        'Authorization' => $auth,
    );
    is($res->code, 200);
    my $content = $mech->json_response;
    is($content->{count}, 1);
    is($content->{page}, 1);
    is($content->{pages}, 1);
    is($content->{per_page}, 20);
    is($content->{total}, 1);
    is(scalar @{$content->{items}}, 1);

    my $ticket = $content->{items}->[0];
    is($ticket->{type}, 'ticket');
    is($ticket->{id}, 1);
    like($ticket->{_url}, qr{$rest_base_path/ticket/1$});
    is(scalar keys %$ticket, 3);
}

# Ticket Search - Fields
{
    my $res = $mech->get("$rest_base_path/tickets?query=id>0&fields=Status,Subject,_hyperlinks",
        'Authorization' => $auth,
    );
    is($res->code, 200);
    my $content = $mech->json_response;
    is(scalar @{$content->{items}}, 1);

    my $ticket = $content->{items}->[0];
    is($ticket->{Subject}, 'Ticket creation using REST');
    is($ticket->{Status}, 'new');

    my $links = $ticket->{_hyperlinks};
    is( @$links, 2, '2 links by default' );
    like( $links->[0]{_url}, qr{$rest_base_path/ticket/1$},         'Self link' );
    like( $links->[1]{_url}, qr{$rest_base_path/ticket/1/history$}, 'History link' );

    is(scalar keys %$ticket, 6);
}

# Ticket Search - Fields, sub objects, no right to see Queues
{
    my $res = $mech->get("$rest_base_path/tickets?query=id>0&fields=Status,Owner,Queue&fields[Queue]=Name,Description&fields[Owner]=Name",
        'Authorization' => $auth,
    );
    is($res->code, 200);
    my $content = $mech->json_response;
    is(scalar @{$content->{items}}, 1);

    my $ticket = $content->{items}->[0];

    is($ticket->{Status}, 'new');
    is($ticket->{Queue}{Name}, '');
    is($ticket->{Queue}{id}, '1');
    is($ticket->{Queue}{type}, 'queue');
    like($ticket->{Queue}{_url}, qr[$rest_base_path/queue/1$]);
    is($ticket->{Owner}{Name}, 'Nobody');
    is(scalar keys %$ticket, 6);
}

# Ticket Search - Fields, sub objects with SeeQueue right
{
    $user->PrincipalObj->GrantRight( Right => 'SeeQueue' );

    my $res = $mech->get("$rest_base_path/tickets?query=id>0&fields=Status,Owner,Queue&fields[Queue]=Name,Description&fields[Owner]=Name",
        'Authorization' => $auth,
    );
    is($res->code, 200);
    my $content = $mech->json_response;
    is(scalar @{$content->{items}}, 1);

    my $ticket = $content->{items}->[0];

    is($ticket->{Status}, 'new');
    is($ticket->{Queue}{Name}, 'General');
    is($ticket->{Queue}{Description}, 'The default queue');
    is($ticket->{Queue}{id}, '1');
    is($ticket->{Queue}{type}, 'queue');
    like($ticket->{Queue}{_url}, qr[$rest_base_path/queue/1$]);
    is($ticket->{Owner}{Name}, 'Nobody');
    is(scalar keys %$ticket, 6);
}

# Ticket Update
{
    my $payload = {
        Subject  => 'Ticket update using REST',
        Priority => 42,
    };

    # Rights Test - No ModifyTicket
    my $res = $mech->put_json($ticket_url,
        $payload,
        'Authorization' => $auth,
    );
    TODO: {
        local $TODO = "RT ->Update isn't introspectable";
        is($res->code, 403);
    };
    is_deeply($mech->json_response, ['Ticket 1: Permission Denied', 'Ticket 1: Permission Denied']);

    $user->PrincipalObj->GrantRight( Right => 'ModifyTicket' );

    $res = $mech->put_json($ticket_url,
        $payload,
        'Authorization' => $auth,
    );
    is($res->code, 200);
    is_deeply($mech->json_response, ["Ticket 1: Priority changed from (no value) to '42'", "Ticket 1: Subject changed from 'Ticket creation using REST' to 'Ticket update using REST'"]);

    $res = $mech->get($ticket_url,
        'Authorization' => $auth,
    );
    is($res->code, 200);

    my $content = $mech->json_response;
    is($content->{Subject}, 'Ticket update using REST');
    is($content->{Priority}, 42);

    # now that we have ModifyTicket, we should have additional hypermedia
    my $links = $content->{_hyperlinks};
    is(scalar @$links, 5);

    is($links->[0]{ref}, 'self');
    is($links->[0]{id}, 1);
    is($links->[0]{type}, 'ticket');
    like($links->[0]{_url}, qr[$rest_base_path/ticket/$ticket_id$]);

    is($links->[1]{ref}, 'history');
    like($links->[1]{_url}, qr[$rest_base_path/ticket/$ticket_id/history$]);

    is($links->[2]{ref}, 'lifecycle');
    like($links->[2]{_url}, qr[$rest_base_path/ticket/$ticket_id/correspond$]);
    is($links->[2]{label}, 'Open It');
    is($links->[2]{update}, 'Respond');
    is($links->[2]{from}, 'new');
    is($links->[2]{to}, 'open');

    is($links->[3]{ref}, 'lifecycle');
    like($links->[3]{_url}, qr[$rest_base_path/ticket/$ticket_id/comment$]);
    is($links->[3]{label}, 'Resolve');
    is($links->[3]{update}, 'Comment');
    is($links->[3]{from}, 'new');
    is($links->[3]{to}, 'resolved');

    is($links->[4]{ref}, 'lifecycle');
    like($links->[4]{_url}, qr[$rest_base_path/ticket/$ticket_id/correspond$]);
    is($links->[4]{label}, 'Reject');
    is($links->[4]{update}, 'Respond');
    is($links->[4]{from}, 'new');
    is($links->[4]{to}, 'rejected');

    # update again with no changes
    $res = $mech->put_json($ticket_url,
        $payload,
        'Authorization' => $auth,
    );
    is($res->code, 200);
    is_deeply($mech->json_response, []);

    $res = $mech->get($ticket_url,
        'Authorization' => $auth,
    );
    is($res->code, 200);

    $content = $mech->json_response;
    is($content->{Subject}, 'Ticket update using REST');
    is($content->{Priority}, 42);

    $payload = { 'Owner' => 'root' };
    $res     = $mech->put_json( $ticket_url, $payload, 'Authorization' => $auth, );
    is( $res->code, 200 );
    is_deeply( $mech->json_response, ["Ticket $ticket_id: Owner changed from Nobody to root"] );

    $user->PrincipalObj->GrantRight( Right => 'OwnTicket' );

    my %result = (
        steal  => 'Owner changed from root to test',
        untake => 'Owner changed from test to Nobody',
        take   => 'Owner changed from Nobody to test',
    );

    for my $action (qw/steal untake take/) {
        $res = $mech->put_json( "$ticket_url/$action", undef, 'Authorization' => $auth, );
        is( $res->code, 200 );
        is_deeply( $mech->json_response, [ $result{$action} ] );
    }

    $payload = {
        Subject => 'Ticket creation using REST',
        Queue   => 'General',
    };
    $res = $mech->post_json( "$rest_base_path/ticket", $payload, 'Authorization' => $auth, );
    is( $res->code, 201 );

    $payload = { MergeInto => $ticket_id };
    $res     = $mech->put_json( $res->header('location'), $payload, 'Authorization' => $auth, );
    is( $res->code, 200 );
    is_deeply( $mech->json_response, ['Merge Successful'] );
}

# Transactions
{
    my $res = $mech->get($ticket_url,
        'Authorization' => $auth,
    );
    is($res->code, 200);

    $res = $mech->get($mech->url_for_hypermedia('history'),
        'Authorization' => $auth,
    );
    is($res->code, 200);

    my $content = $mech->json_response;
    is($content->{count}, 14);
    is($content->{page}, 1);
    is($content->{per_page}, 20);

    is($content->{total}, undef, 'No total');
    is(scalar @{$content->{items}}, 14);

    for my $txn (@{ $content->{items} }) {
        is($txn->{type}, 'transaction');
        like($txn->{_url}, qr{$rest_base_path/transaction/\d+$});
    }
}

# Transactions with paging
{
    my $res = $mech->get($ticket_url,
        'Authorization' => $auth,
    );
    is($res->code, 200);

    my $history_pages_url = $mech->url_for_hypermedia('history');

    # Set low per_page to get at least two pages
    $history_pages_url .= '?per_page=10';
    $res = $mech->get($history_pages_url,
        'Authorization' => $auth,
    );
    is($res->code, 200);

    my $content = $mech->json_response;
    is($content->{count}, 10);
    is($content->{page}, 1);
    is($content->{per_page}, 10);
    is($content->{prev_page}, undef, 'No prev_page');
    is($content->{next_page}, $history_pages_url . '&page=2');

    is($content->{total}, undef, 'No total');
    is(scalar @{$content->{items}}, 10);

    for my $txn (@{ $content->{items} }) {
        is($txn->{type}, 'transaction');
        like($txn->{_url}, qr{$rest_base_path/transaction/\d+$});
    }

    # Get next_page
    $res = $mech->get($content->{next_page},
        'Authorization' => $auth,
    );
    is($res->code, 200);

    $content = $mech->json_response;
    is($content->{count}, 4);
    is($content->{page}, 2);
    is($content->{per_page}, 10);
    is($content->{next_page}, undef, 'No next_page');
    is($content->{prev_page}, $history_pages_url . '&page=1');

    is($content->{total}, undef, 'No total');
    is(scalar @{$content->{items}}, 4);

    for my $txn (@{ $content->{items} }) {
        is($txn->{type}, 'transaction');
        like($txn->{_url}, qr{$rest_base_path/transaction/\d+$});
    }

    # Back to prev_page
    $res = $mech->get($content->{prev_page},
        'Authorization' => $auth,
    );
    is($res->code, 200);

    $content = $mech->json_response;
    is($content->{count}, 10);
    is($content->{page}, 1);
    is($content->{per_page}, 10);
    is($content->{prev_page}, undef, 'No prev_page');
    is($content->{next_page}, $history_pages_url . '&page=2');

    is($content->{total}, undef, 'No total');
    is(scalar @{$content->{items}}, 10);

    for my $txn (@{ $content->{items} }) {
        is($txn->{type}, 'transaction');
        like($txn->{_url}, qr{$rest_base_path/transaction/\d+$});
    }
}

# Ticket Reply
{
    # we know from earlier tests that look at hypermedia without ReplyToTicket
    # that correspond wasn't available, so we don't need to check again here

    $user->PrincipalObj->GrantRight( Right => 'ReplyToTicket' );

    my $res = $mech->get($ticket_url,
        'Authorization' => $auth,
    );
    is($res->code, 200);
    my $content = $mech->json_response;

    my ($hypermedia) = grep { $_->{ref} eq 'correspond' } @{ $content->{_hyperlinks} };
    ok($hypermedia, 'got correspond hypermedia');
    like($hypermedia->{_url}, qr[$rest_base_path/ticket/$ticket_id/correspond$]);

    $res = $mech->post($mech->url_for_hypermedia('correspond'),
        'Authorization' => $auth,
        'Content-Type' => 'text/plain',
        'Content' => 'Hello from hypermedia!',
    );
    is($res->code, 201);
    cmp_deeply($mech->json_response, [re(qr/Correspondence added|Message recorded/)]);

    like($res->header('Location'), qr{$rest_base_path/transaction/\d+$});
    $res = $mech->get($res->header('Location'),
        'Authorization' => $auth,
    );
    is($res->code, 200);
    $content = $mech->json_response;
    is($content->{Type}, 'Correspond');
    is($content->{TimeTaken}, 0);
    is($content->{Object}{type}, 'ticket');
    is($content->{Object}{id}, $ticket_id);

    $res = $mech->get($mech->url_for_hypermedia('attachment'),
        'Authorization' => $auth,
    );
    is($res->code, 200);
    $content = $mech->json_response;
    is($content->{Content}, encode_base64('Hello from hypermedia!'));
    is($content->{ContentType}, 'text/plain');
}

# Ticket Comment
{
    my $payload = {
        Content     => "<i>(hello secret camera \x{5e9}\x{5dc}\x{5d5}\x{5dd})</i>",
        ContentType => 'text/html',
        Subject     => 'shh',
        TimeTaken   => 129,
    };

    # we know from earlier tests that look at hypermedia without ReplyToTicket
    # that correspond wasn't available, so we don't need to check again here

    $user->PrincipalObj->GrantRight( Right => 'CommentOnTicket' );

    my $res = $mech->get($ticket_url,
        'Authorization' => $auth,
    );
    is($res->code, 200);
    my $content = $mech->json_response;

    my ($hypermedia) = grep { $_->{ref} eq 'comment' } @{ $content->{_hyperlinks} };
    ok($hypermedia, 'got comment hypermedia');
    like($hypermedia->{_url}, qr[$rest_base_path/ticket/$ticket_id/comment$]);

    $res = $mech->post_json($mech->url_for_hypermedia('comment'),
        $payload,
        'Authorization' => $auth,
    );
    is($res->code, 201);
    cmp_deeply($mech->json_response, [re(qr/Comments added|Message recorded/)]);

    my $txn_url = $res->header('Location');
    like($txn_url, qr{$rest_base_path/transaction/\d+$});
    $res = $mech->get($txn_url,
        'Authorization' => $auth,
    );
    is($res->code, 403);

    $user->PrincipalObj->GrantRight( Right => 'ShowTicketComments' );

    $res = $mech->get($txn_url,
        'Authorization' => $auth,
    );
    is($res->code, 200);
    $content = $mech->json_response;
    is($content->{Type}, 'Comment');
    is($content->{TimeTaken}, 129);
    is($content->{Object}{type}, 'ticket');
    is($content->{Object}{id}, $ticket_id);

    $res = $mech->get($mech->url_for_hypermedia('attachment'),
        'Authorization' => $auth,
    );
    is($res->code, 200);
    $content = $mech->json_response;
    is($content->{Subject}, 'shh');

    # Note below: D7 A9 is the UTF-8 encoding of U+5E9, etc.
    is($content->{Content}, encode_base64("<i>(hello secret camera \xD7\xA9\xD7\x9C\xD7\x95\xD7\x9D)</i>"));
    is($content->{ContentType}, 'text/html');
}

# Ticket Reply, JSON request, missing Content
{
    my $res = $mech->get($ticket_url,
        'Authorization' => $auth,
    );
    is($res->code, 200);
    my $content = $mech->json_response;

    my ($hypermedia) = grep { $_->{ref} eq 'correspond' } @{ $content->{_hyperlinks} };
    ok($hypermedia, 'got correspond hypermedia');
    like($hypermedia->{_url}, qr[$rest_base_path/ticket/$ticket_id/correspond$]);

    $res = $mech->post($mech->url_for_hypermedia('correspond'),
        'Authorization' => $auth,
        'Content-Type' => 'application/json',
        'Content' => '{"Subject":"No body!"}',
    );
    is($res->code, 201);

    cmp_deeply($mech->json_response, [re(qr/Correspondence added|Message recorded/)]);
}

# Ticket Reply, changing status
{
    my $res = $mech->get($ticket_url,
        'Authorization' => $auth,
    );
    is($res->code, 200);
    my $content = $mech->json_response;

    my ($hypermedia) = grep { $_->{ref} eq 'correspond' } @{ $content->{_hyperlinks} };
    ok($hypermedia, 'got correspond hypermedia');
    like($hypermedia->{_url}, qr[$rest_base_path/ticket/$ticket_id/correspond$]);

    $res = $mech->post($mech->url_for_hypermedia('correspond'),
        'Authorization' => $auth,
        'Content-Type' => 'application/json',
        'Content' => '{"Subject":"I am a-changing the status!","ContentType":"text/plain","Content":"Foo","Status":"rejected"}',
    );
    is($res->code, 201);

    cmp_deeply($mech->json_response, [re(qr/Correspondence added|Message recorded/), "Status changed from 'open' to 'rejected'"]);

    like($res->header('Location'), qr{$rest_base_path/transaction/\d+$});
    $res = $mech->get($res->header('Location'),
        'Authorization' => $auth,
    );
    is($res->code, 200);
    $content = $mech->json_response;
    is($content->{Type}, 'Correspond');
    is($content->{TimeTaken}, 0);
    is($content->{Object}{type}, 'ticket');
    is($content->{Object}{id}, $ticket_id);

    $res = $mech->get($mech->url_for_hypermedia('attachment'),
        'Authorization' => $auth,
    );
    is($res->code, 200);
    $content = $mech->json_response;
    is($content->{Content}, encode_base64('Foo')),
    is($content->{ContentType}, 'text/plain');

    # Check that ticket status was updated
    $res = $mech->get($ticket_url,
        'Authorization' => $auth,
    );
    is($res->code, 200);
    $content = $mech->json_response;
    is($content->{Status}, 'rejected', "Ticket status really was changed");

    # Try an invalid status
    $res = $mech->post($mech->url_for_hypermedia('correspond'),
        'Authorization' => $auth,
        'Content-Type' => 'application/json',
        'Content' => '{"Subject":"I am a-changing the status!","ContentType":"text/plain","Content":"Foo","Status":"bahaha-youre-so-funny"}',
    );
    is($res->code, 201);

    cmp_deeply($mech->json_response, [re(qr/Correspondence added|Message recorded/), "Status 'bahaha-youre-so-funny' isn't a valid status for this ticket."]);

    $res = $mech->get($ticket_url,
        'Authorization' => $auth,
    );
    is($res->code, 200);
    $content = $mech->json_response;
    is($content->{Status}, 'open', "Ticket status really was not changed to illegal value");

    # Comment and change status
    $res = $mech->post($mech->url_for_hypermedia('comment'),
        'Authorization' => $auth,
        'Content-Type' => 'application/json',
        'Content' => '{"Subject":"I am a-changing the status in a comment!","ContentType":"text/plain","Content":"Foo","Status":"rejected"}',
    );
    is($res->code, 201);

    cmp_deeply($mech->json_response, ['Comments added', "Status changed from 'open' to 'rejected'"]);

    $res = $mech->get($ticket_url,
        'Authorization' => $auth,
    );
    is($res->code, 200);
    $content = $mech->json_response;
    is($content->{Status}, 'rejected', "Ticket status really was changed during a comment");

}

# Ticket Sorted Search
{
    my $ticket2 = RT::Ticket->new($RT::SystemUser);
    ok(my ($ticket2_id) = $ticket2->Create(Queue => 'General', Subject => 'Ticket for test'));
    my $ticket3 = RT::Ticket->new($RT::SystemUser);
    ok(my ($ticket3_id) = $ticket3->Create(Queue => 'General', Subject => 'Ticket for test'));
    my $ticket4 = RT::Ticket->new($RT::SystemUser);
    ok(my ($ticket4_id) = $ticket4->Create(Queue => 'General', Subject => 'Ticket to test sorted search'));

    my $res = $mech->get("$rest_base_path/tickets?query=Subject LIKE 'test'&orderby=Subject&order=DESC&orderby=id",
        'Authorization' => $auth,
    );
    is($res->code, 200);
    my $content = $mech->json_response;
    is($content->{count}, 3);
    is($content->{page}, 1);
    is($content->{per_page}, 20);
    is($content->{total}, 3);
    is(scalar @{$content->{items}}, 3);

    my $first_ticket = $content->{items}->[0];
    is($first_ticket->{type}, 'ticket');
    is($first_ticket->{id}, $ticket4_id);
    like($first_ticket->{_url}, qr{$rest_base_path/ticket/$ticket4_id$});

    my $second_ticket = $content->{items}->[1];
    is($second_ticket->{type}, 'ticket');
    is($second_ticket->{id}, $ticket2_id);
    like($second_ticket->{_url}, qr{$rest_base_path/ticket/$ticket2_id$});

    my $third_ticket = $content->{items}->[2];
    is($third_ticket->{type}, 'ticket');
    is($third_ticket->{id}, $ticket3_id);
    like($third_ticket->{_url}, qr{$rest_base_path/ticket/$ticket3_id$});
}

# Ticket Creation - with attachments
{
    my $payload = {
        Subject => 'Ticket creation using REST, with attachments.',
        Queue   => 'General',
        Content => 'Testing ticket creation with attachments using REST API.',
        Attachments => [
            {   FileName    => 'plain.txt',
                FileType    => 'text/plain',
                FileContent => MIME::Base64::encode_base64('Hello, World!')
            },
            {   FileName    => 'html.htm',
                FileType    => 'text/html',
                FileContent => MIME::Base64::encode_base64(
                    encode( 'UTF-8', "<p><i>Easy</i> as \x{03c0}</p>" )
                ),
            },
            {   FileName => 'moon.png',
                FileType => 'image/png',
                FileContent =>
                    'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAYAAAAf8/9hAAAABHNCSVQICAgIfAhkiAAAAAlwSFlzAAAGQAAABkABchkaRQAAABl0RVh0U29mdHdhcmUAd3d3Lmlua3NjYXBlLm9yZ5vuPBoAAADfSURBVDiNndM9TsNAFATgzy5yjZSAE85JBygETgENUPF3iBCitHAFQkcIhZ/Ryn9gRlrZmp2Z3ef3TBOHOMULPrDBMrhpi/4HI5xjix2+4nmJRbx/Yh7ahvkpRPVV4QDXwT3UQy46zGkAZDgK/iytefvHgCrkJsqZUH6cLnNbABSxd5Jhhf1IbkMXv8Qux7hH1Ic1xvk/jBWy6gavumvtwx7ectwZXkKh7MA95XgObeOtpI2U4zl0kGbpxgiPvwQUcXLrKFchc82f6Ur0PK49azOnmOI4TBu84zm4SV38DeIVYkrYJyNbAAAAAElFTkSuQmCC'
            },
        ]
    };

    my $res = $mech->post_json( "$rest_base_path/ticket", $payload,
        'Authorization' => $auth, );
    is( $res->code, 201 );
    ok( $ticket_url = $res->header('location') );
    ok( ($ticket_id) = $ticket_url =~ qr[/ticket/(\d+)] );
}

# We have the attachments added above
{
    my $ticket = RT::Ticket->new($user);
    $ticket->Load($ticket_id);
    my $transaction_id = $ticket->Transactions->Last->id;
    my $attachments    = $ticket->Attachments->ItemsArrayRef;

    # The 5 attachments are:
    # 1) Top-level multipart
    # 2) Top-level ticket content
    # 3-5) The three attachments added in the Attachments array
    is( scalar(@$attachments), 5 );

    is( $attachments->[0]->ContentType, 'multipart/mixed' );

    is( $attachments->[1]->ContentType, 'text/plain' );
    is( $attachments->[1]->Content,
        'Testing ticket creation with attachments using REST API.' );

    is( $attachments->[2]->ContentType, 'text/plain' );
    is( $attachments->[2]->Filename,    'plain.txt' );
    is( $attachments->[2]->Content,     'Hello, World!' );

    is( $attachments->[3]->ContentType, 'text/html' );
    is( $attachments->[3]->Filename,    'html.htm' );
    is( $attachments->[3]->Content,     "<p><i>Easy</i> as \x{03c0}</p>" );

    is( $attachments->[4]->ContentType, 'image/png' );
    is( $attachments->[4]->Filename,    'moon.png' );
    like( $attachments->[4]->Content, qr/IHDR/, "Looks like a PNG image" );
}

# Ticket Creation - with attachments, using multipart/form-data
my $json = JSON->new->utf8;
{
    my $plain_name = 'plain.txt';
    my $plain_path = RT::Test::get_relocatable_file($plain_name, 'data');
    my $html_name  = 'html.htm';
    my $html_path  = RT::Test::get_relocatable_file($html_name, 'data');
    my $img_name   = 'image.png';
    my $img_path   = RT::Test::get_relocatable_file($img_name, 'data');

    my $payload = {
        Subject => 'Ticket creation using REST, multipart/form-data, with attachments.',
        Queue   => 'General',
        Content => 'Testing ticket creation, multipart/form-data, with attachments using REST API.',
    };

    my $res = $mech->post( "$rest_base_path/ticket", $payload,
                           'Authorization' => $auth,
                           'Content_Type' => 'form-data',
                           'Content' => [
                               'JSON' => $json->encode($payload),
                               'Attachments' => [$plain_path, $plain_name, 'text/plain'],
                               'Attachments' => [$html_path,  $html_name,  'text/html' ],
                               'Attachments' => [$img_path,   $img_name,   'image/png' ]
                           ]);
    is( $res->code, 201 );
    ok( $ticket_url = $res->header('location') );
    ok( ($ticket_id) = $ticket_url =~ qr[/ticket/(\d+)] );
}

# Validate that the ticket was created correctly

{
    my $ticket = RT::Ticket->new($user);
    $ticket->Load($ticket_id);
    my $transaction_id = $ticket->Transactions->Last->id;
    my $attachments    = $ticket->Attachments->ItemsArrayRef;

    # The 5 attachments are:
    # 1) Top-level multipart
    # 2) Top-level ticket content
    # 3-5) The three attachments added in the Attachments array
    is( scalar(@$attachments), 5 );

    is( $attachments->[0]->ContentType, 'multipart/mixed' );

    is( $attachments->[1]->ContentType, 'text/plain' );
    is( $attachments->[1]->Content,
        'Testing ticket creation, multipart/form-data, with attachments using REST API.' );

    is( $attachments->[2]->ContentType, 'text/plain' );
    is( $attachments->[2]->Filename,    'plain.txt' );
    is( $attachments->[2]->Content,     "Hello, World!\n" );

    is( $attachments->[3]->ContentType, 'text/html' );
    is( $attachments->[3]->Filename,    'html.htm' );
    is( $attachments->[3]->Content,     "<p><i>Easy</i> as \x{03c0}</p>\n" );

    is( $attachments->[4]->ContentType, 'image/png' );
    is( $attachments->[4]->Filename,    'image.png' );
    like( $attachments->[4]->Content, qr/IHDR/, "Looks like a PNG image" );
}

# Ticket Creation - with custom field uploads, using multipart/form-data
{
    my $image_cf = RT::Test->load_or_create_custom_field( Name => 'Image', Queue => 'General', Type => 'Image' );
    $user->PrincipalObj->GrantRight( Right => $_ ) for qw/SeeCustomField ModifyCustomField/;

    my $img_name = 'image.png';
    my $img_path = RT::Test::get_relocatable_file( $img_name, 'data' );
    my $img_content = do {
        local $/;
        open my $fh, '<', $img_path or die $!;
        <$fh>;
    };

    my $payload  = {
        Subject      => 'Ticket creation using REST, multipart/form-data, with custom field uploads',
        Queue        => 'General',
        Content      => 'Testing ticket creation, multipart/form-data, with custom field uploads using REST API.',
        CustomFields => { Image => { UploadField => 'image' } },
    };

    my $res = $mech->post(
        "$rest_base_path/ticket",
        $payload,
        'Authorization' => $auth,
        'Content_Type'  => 'form-data',
        'Content'       => [
            'JSON'  => $json->encode($payload),
            'image' => [ $img_path, $img_name, 'image/png' ],
        ],
    );
    is( $res->code, 201 );
    ok( $ticket_url = $res->header('location') );
    ok( ($ticket_id) = $ticket_url =~ qr[/ticket/(\d+)] );

    my $ticket = RT::Ticket->new($user);
    $ticket->Load($ticket_id);
    my $value = $ticket->CustomFieldValues( $image_cf )->First;
    is( $value->Content, 'image.png', 'image file name');
    is( $value->LargeContent, $img_content, 'image file content');
}

# Ticket Search - Role Fields
{

    my $payload = {
        Subject   => 'Ticket creation using REST',
        Queue     => 'General',
        Content   => 'Testing ticket creation using REST API.',
        Requestor => 'alice@example.com',
        Cc        => 'alice@example.com, bob@example.com',
        AdminCc   => 'root@example.com',
    };

    my $res = $mech->post_json( "$rest_base_path/ticket", $payload, 'Authorization' => $auth, );
    is( $res->code, 201 );
    ok( my $ticket_url = $res->header('location') );
    ok( my ($ticket_id) = $ticket_url =~ qr[/ticket/(\d+)] );

    $res = $mech->get( "$rest_base_path/tickets?query=id=$ticket_id&fields=Requestor,Cc,AdminCc",
        'Authorization' => $auth, );
    is( $res->code, 200 );
    my $content = $mech->json_response;
    is( scalar @{ $content->{items} }, 1 );

    my $ticket = $content->{items}->[0];
    is( $ticket->{Requestor}[0]{id}, 'alice@example.com', 'Requestor id in search result' );
    is( $ticket->{Cc}[0]{id},        'alice@example.com', 'Cc id in search result' );
    is( $ticket->{Cc}[1]{id},        'bob@example.com',   'Cc id in search result' );
    is( $ticket->{AdminCc}[0]{id},   'root@example.com',  'AdminCc id in search result' );
}

# Ticket Search - JSON query
{
    my $sorted_subject = 'Ticket to test sorted search';
    my $upload_subject = 'Ticket creation using REST, multipart/form-data, with custom field uploads';

    my $res = $mech->post_json( "$rest_base_path/tickets",
        [ { field => 'Subject', value => $sorted_subject } ],
        'Authorization' => $auth,
    );
    is( $res->code, 200 );
    is( $mech->json_response->{count}, 1, 'JSON body searches tickets' );

    my $query = uri_escape( $json->encode( [ { field => 'Subject', value => $sorted_subject } ] ) );
    $res = $mech->get( "$rest_base_path/tickets?query=$query", 'Authorization' => $auth );
    is( $res->code, 200 );
    is( $mech->json_response->{count}, 1, 'JSON query parameter searches tickets' );

    $res = $mech->post_json( "$rest_base_path/tickets", [], 'Authorization' => $auth );
    is( $res->code, 200 );
    is( $mech->json_response->{count}, 0, 'empty JSON body finds no tickets' );

    $res = $mech->post_json( "$rest_base_path/tickets?query=Subject = '$sorted_subject'",
        [ { field => 'Subject', value => 'no such subject' } ],
        'Authorization' => $auth,
    );
    is( $res->code, 200 );
    is( $mech->json_response->{count}, 1, 'query parameter takes precedence over JSON body' );

    $res = $mech->get( "$rest_base_path/tickets?simple=1&query=sorted", 'Authorization' => $auth );
    is( $res->code, 200 );
    is( $mech->json_response->{count}, 1, 'simple search' );

    $res = $mech->get( "$rest_base_path/tickets?query=Subject LIKE '[sorted]'", 'Authorization' => $auth );
    is( $res->code, 200, 'TicketSQL containing [' );

    $res = $mech->get( "$rest_base_path/tickets?simple=1&query=[sorted]", 'Authorization' => $auth );
    is( $res->code, 200, 'simple search starting with [' );

    $res = $mech->post( "$rest_base_path/tickets",
        'Authorization' => $auth,
        Content         => 'query=id=1&fields=Queue&fields[Queue]=Name',
    );
    is( $res->code, 200, 'form body containing [' );

    $res = $mech->post_json( "$rest_base_path/tickets",
        [ { field => 'Subject', value => $upload_subject }, { field => 'CF.{Image}', value => 'image.png' } ],
        'Authorization' => $auth,
    );
    is( $res->code, 200 );
    is( $mech->json_response->{count}, 1, 'JSON search by Subject and custom field' );

    $res = $mech->post_json( "$rest_base_path/tickets",
        [ { field => 'Subject', value => $sorted_subject }, { field => 'CF.{Image}', value => 'image.png' } ],
        'Authorization' => $auth,
    );
    is( $res->code, 200 );
    is( $mech->json_response->{count}, 0, 'Subject is not dropped when followed by a custom field' );

    $res = $mech->post_json( "$rest_base_path/tickets",
        [ { field => 'CF.{Image}', value => 'image.png' }, { field => 'Subject', value => $sorted_subject } ],
        'Authorization' => $auth,
    );
    is( $res->code, 200 );
    is( $mech->json_response->{count}, 0, 'Subject is not dropped when preceded by a custom field' );

    my $deleted = RT::Test->create_ticket( Queue => 'General', Subject => 'Deleted ticket for JSON search' );
    my ( $ret, $msg ) = $deleted->SetStatus('deleted');
    ok( $ret, $msg );

    $res = $mech->post_json( "$rest_base_path/tickets",
        [ { field => 'Subject', value => 'Deleted ticket for JSON search' } ],
        'Authorization' => $auth,
    );
    is( $res->code, 200 );
    is( $mech->json_response->{count}, 0, 'deleted ticket is not returned' );
    is( $mech->json_response->{total}, 0, 'deleted ticket is not counted' );
}

# Content-Length for non-ASCII responses
{
    # A string that mixes multi-byte UTF-8 characters with code points above
    # U+00FF, so a response body is unambiguously non-ASCII.
    my $unicode = "Test \x{e9}\x{e1}\x{159}\x{161} \x{2603} \x{41a}\x{43e}";

    # Assert the body is a UTF-8 octet stream with a matching Content-Length,
    # then return the decoded structure.
    my $check_response_bytes = sub {
        my ( $res, $desc ) = @_;
        local $Test::Builder::Level = $Test::Builder::Level + 1;

        my $content = $res->content;

        ok( $content !~ /[^\x00-\xff]/,
            "$desc: body is an octet string, not wide characters" );

        is( $res->header('Content-Length'),
            length($content),
            "$desc: Content-Length matches body byte length" );

        my $data = eval { JSON->new->utf8->decode($content) };
        ok( $data, "$desc: body is complete, parseable UTF-8 JSON" )
            or diag("decode failed: $@");

        return $data;
    };

    my $cf = RT::Test->load_or_create_custom_field(
        Name  => 'UTF8 Test CF',
        Type  => 'FreeformSingle',
        Queue => 'General',
    );
    ok( $cf->id, 'created custom field for non-ASCII value' );

    my $res = $mech->post_json(
        "$rest_base_path/ticket",
        {   Queue   => 'General',
            Subject => $unicode,
            Content => 'Testing Content-Length for non-ASCII responses.',
        },
        'Authorization' => $auth,
    );
    is( $res->code, 201, 'created ticket with non-ASCII subject' );
    ok( ( my $url = $res->header('location') ), 'got ticket location' );
    ok( ( my ($id) = $url =~ qr[/ticket/(\d+)] ), 'got ticket id' );

    # GET an individual record (Resource/Record/Readable.pm)
    $res = $mech->get( $url, 'Authorization' => $auth );
    is( $res->code, 200, 'fetched ticket' );
    my $data = $check_response_bytes->( $res, 'GET /ticket/:id' );
    is( $data->{Subject}, $unicode,
        'GET /ticket/:id: non-ASCII subject survived the round trip' )
        if $data;

    # GET a collection listing (Resource/Collection.pm)
    $res = $mech->get( "$rest_base_path/tickets?query=id=$id&fields=Subject",
        'Authorization' => $auth );
    is( $res->code, 200, 'fetched ticket collection' );
    $data = $check_response_bytes->( $res, 'GET /tickets' );
    is( $data->{items}[0]{Subject},
        $unicode, 'GET /tickets: non-ASCII subject survived the round trip' )
        if $data;

  # POST a comment whose result echoes a non-ASCII value (Resource/Message.pm)
    $res = $mech->post_json(
        "$rest_base_path/ticket/$id/comment",
        {   Content =>
                'Adding a comment with a non-ASCII custom field value.',
            ContentType  => 'text/plain',
            CustomFields => { $cf->id => $unicode },
        },
        'Authorization' => $auth,
    );
    is( $res->code, 201, 'added comment' );
    $data = $check_response_bytes->( $res, 'POST /ticket/:id/comment' );
    ok( ( $data && grep { index( $_, "\x{2603}" ) >= 0 } @$data ),
        'POST /ticket/:id/comment: result echoes the non-ASCII value'
      )
        if defined $data;

    # POST search over a collection (Collection/ProcessPOSTasGET.pm)
    $res
        = $mech->post_json(
        "$rest_base_path/tickets?query=id=$id&fields=Subject",
        [], 'Authorization' => $auth, );
    is( $res->code, 200, 'searched tickets via POST' );
    $data = $check_response_bytes->( $res, 'POST /tickets (search)' );
    is( $data->{items}[0]{Subject},
        $unicode, 'POST /tickets: non-ASCII subject survived the round trip' )
        if $data;
}

# The tests above granted rights globally, which would reach the Secret queue below.
$user->PrincipalObj->RevokeRight( Right => $_ ) for qw(
    CreateTicket ShowTicket SeeQueue ModifyTicket
    OwnTicket ReplyToTicket CommentOnTicket ShowTicketComments
);

my $general = RT::Queue->new( RT->SystemUser );
$general->Load('General');

RT::Test->add_rights(
    {   Principal => $user,
        Right     => [qw(SeeQueue CreateTicket ShowTicket ModifyTicket)],
        Object    => $general,
    },
);

my $secret = RT::Queue->new( RT->SystemUser );
my ( $secret_id, $secret_msg ) = $secret->Create( Name => 'Secret' );
ok( $secret_id, "Created Secret queue: $secret_msg" );

my $hidden = RT::Ticket->new( RT->SystemUser );
my ( $hidden_id, undef, $hidden_msg ) = $hidden->Create(
    Queue   => $secret->Id,
    Subject => 'Confidential incident',
);
ok( $hidden_id, "Created hidden ticket #$hidden_id: $hidden_msg" );

RT::Principal->InvalidateACLCache();
{
    my $as_user = RT::Ticket->new( RT::CurrentUser->new($user) );
    $as_user->Load($hidden_id);
    ok( !$as_user->CurrentUserHasRight('ShowTicket'),
        'The hidden ticket cannot be read' );
    ok( !$as_user->CurrentUserHasRight('ModifyTicket'),
        'The hidden ticket cannot be modified' );
}

diag "EffectiveId cannot be set on create";
{
    my $before = do {
        my $t = RT::Ticket->new( RT->SystemUser );
        $t->Load($hidden_id);
        $t->Transactions->Count;
    };

    # Had EffectiveId stuck, RT::Tickets would skip the new ticket and Load would resolve to the
    # hidden one, so find it by id.
    my $max_id = $RT::Handle->dbh->selectrow_array('SELECT MAX(id) FROM Tickets') || 0;

    my $res = $mech->post_json(
        "$rest_base_path/ticket",
        {   Queue       => 'General',
            Subject     => 'Ticket with an EffectiveId',
            Content     => 'CONTENT-MARKER',
            EffectiveId => $hidden_id,
            Attachments => [
                {   FileName    => 'attachment.txt',
                    FileType    => 'text/plain',
                    FileContent => encode_base64('ATTACHMENT-MARKER'),
                },
            ],
        },
        'Authorization' => $auth,
    );
    is( $res->code, 201, 'Ticket created' );
    isnt( $mech->json_response->{id}, $hidden_id,
        'Response does not report the hidden ticket as the created one' );

    my $new = RT::Ticket->new( RT->SystemUser );
    $new->LoadById( $max_id + 1 );
    is( $new->Subject, 'Ticket with an EffectiveId',
        'Loaded the ticket the request inserted' );
    is( $new->__Value('EffectiveId'), $new->id,
        'New ticket points at itself, not at the hidden ticket' );

    my $target = RT::Ticket->new( RT->SystemUser );
    $target->Load($hidden_id);
    is( $target->Transactions->Count, $before,
        'Hidden ticket gained no transactions' );

    my $txns   = $target->Transactions;
    my $marked = 0;
    while ( my $txn = $txns->Next ) {
        my $attachments = $txn->Attachments;
        while ( my $attachment = $attachments->Next ) {
            my $content = $attachment->Content // '';
            $marked++ if $content =~ /CONTENT-MARKER|ATTACHMENT-MARKER/;
            $marked++ if ( $attachment->Filename // '' ) eq 'attachment.txt';
        }
    }
    is( $marked, 0, 'No content or attachments reached the hidden ticket' );
}

diag "EffectiveId cannot be set on update";
{
    my $ticket = RT::Ticket->new( RT->SystemUser );
    my ($ticket_id) = $ticket->Create( Queue => $general->Id, Subject => 'Ordinary ticket' );

    my $res = $mech->put_json(
        "$rest_base_path/ticket/$ticket_id",
        { EffectiveId => $hidden_id },
        'Authorization' => $auth,
    );
    is( $res->code, 200, 'Update accepted' );

    my $check = RT::Ticket->new( RT->SystemUser );
    $check->LoadById($ticket_id);
    is( $check->__Value('EffectiveId'), $ticket_id,
        'Ticket still points at itself after the update' );
}

diag "Creator and Created cannot be set on create";
{
    my $res = $mech->post_json(
        "$rest_base_path/ticket",
        {   Queue   => 'General',
            Subject => 'Ticket with a Creator',
            Content => 'Attributed to someone else',
            Creator => RT->SystemUser->Id,
            Created => '2000-01-01 00:00:00',
        },
        'Authorization' => $auth,
    );
    is( $res->code, 201, 'Ticket created' );

    my $new = RT::Ticket->new( RT->SystemUser );
    $new->Load( $mech->json_response->{id} );
    is( $new->Creator, $user->Id, 'Creator is the requesting user' );
    isnt( substr( $new->Created, 0, 4 ), '2000', 'Created is the current time' );
}

diag "IsMerged cannot be set on update";
{
    my $ticket = RT::Ticket->new( RT->SystemUser );
    my ($ticket_id) = $ticket->Create( Queue => $general->Id, Subject => 'Findable ticket' );

    my $visible = sub {
        my $tickets = RT::Tickets->new( RT->SystemUser );
        $tickets->FromSQL("id = $ticket_id");
        return $tickets->Count;
    };
    is( $visible->(), 1, 'Ticket is findable before the update' );

    my $res = $mech->put_json(
        "$rest_base_path/ticket/$ticket_id",
        { IsMerged => 1 },
        'Authorization' => $auth,
    );
    is( $res->code, 200, 'Update accepted' );

    my $check = RT::Ticket->new( RT->SystemUser );
    $check->LoadById($ticket_id);
    is( $check->__Value('IsMerged'), undef, 'IsMerged still unset' );
    is( $visible->(), 1, 'Ticket is still findable after the update' );
}

diag "Type is settable on create and unchangeable afterwards";
{
    # Type stays settable on create because that is how REST2 clients make reminders.
    my $res = $mech->post_json(
        "$rest_base_path/ticket",
        {   Queue   => 'General',
            Subject => 'A reminder',
            Type    => 'reminder',
        },
        'Authorization' => $auth,
    );
    is( $res->code, 201, 'Ticket created' );

    my $reminder = RT::Ticket->new( RT->SystemUser );
    $reminder->LoadById( $mech->json_response->{id} );
    is( $reminder->__Value('Type'), 'reminder', 'Created ticket is a reminder' );

    my $ticket = RT::Ticket->new( RT->SystemUser );
    my ($ticket_id) = $ticket->Create( Queue => $general->Id, Subject => 'Findable by type' );
    $mech->put_json(
        "$rest_base_path/ticket/$ticket_id",
        { Type => 'approval' },
        'Authorization' => $auth,
    );

    my $check = RT::Ticket->new( RT->SystemUser );
    $check->LoadById($ticket_id);
    is( $check->__Value('Type'), 'ticket', 'Existing ticket Type unchanged' );

    my $tickets = RT::Tickets->new( RT->SystemUser );
    $tickets->FromSQL("id = $ticket_id");
    is( $tickets->Count, 1, 'Ticket is still findable' );
}

done_testing;
