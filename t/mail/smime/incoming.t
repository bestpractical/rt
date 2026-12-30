use strict;
use warnings;

use RT::Test::Crypt SMIME => 1, tests => undef, actual_server => 1;
my $test = 'RT::Test::Crypt';

use IPC::Run3 'run3';
use String::ShellQuote 'shell_quote';
use RT::Tickets;
use Test::Warn;
use Test::Deep;

my ($url, $m) = RT::Test->started_ok;
ok $m->login, "logged in";

# configure key for General queue
$test->smime_import_key('sender@example.com');
my $queue = RT::Test->load_or_create_queue(
    Name              => 'General',
    CorrespondAddress => 'sender@example.com',
    CommentAddress    => 'sender@example.com',
);
ok $queue && $queue->id, 'loaded or created queue';

my $user = RT::Test->load_or_create_user(
    Name => 'root@example.com',
    EmailAddress => 'root@example.com',
);
$test->smime_import_key('root@example.com.crt', $user);
RT::Test->add_rights( Principal => $user, Right => 'SuperUser', Object => RT->System );

my $mail = RT::Test->open_mailgate_ok($url);
print $mail <<EOF;
From: root\@localhost
To: rt\@$RT::rtname
Subject: This is a test of new ticket creation as root

Blah!
Foob!
EOF
RT::Test->close_mailgate_ok($mail);

{
    my $tick = RT::Test->last_ticket;
    is( $tick->Subject,
        'This is a test of new ticket creation as root',
        "Created the ticket"
    );
    my $txn = $tick->Transactions->First;
    like(
        $txn->Attachments->First->Headers,
        qr/^X-RT-Incoming-Encryption: Not encrypted/m,
        'recorded incoming mail that is not encrypted'
    );
    like( $txn->Attachments->First->Content, qr'Blah');
    my ($msg) = @{ $txn->Attachments->ItemsArrayRef };
    my @status = $msg->CryptStatus;
    cmp_deeply( \@status, [], 'Got expected crypt status (Empty array)' );
}

{
    # test for encrypted mail
    my $buf = '';
    run3(
        shell_quote(
            qw(openssl smime -encrypt  -des3),
            -from    => 'root@example.com',
            -to      => 'sender@example.com',
            -subject => "Encrypted message for queue",
            $test->smime_key_path('sender@example.com.crt'),
        ),
        \"Subject: test\n\norzzzzzz",
        \$buf,
        \*STDERR
    );

    my ($status, $tid) = RT::Test->send_via_mailgate( $buf );
    is ($status >> 8, 0, "The mail gateway exited normally");

    my $tick = RT::Ticket->new( $RT::SystemUser );
    $tick->Load( $tid );
    is( $tick->Subject, 'Encrypted message for queue',
        "Created the ticket"
    );

    my $txn = $tick->Transactions->First;
    my ($msg, $attach, $orig) = @{$txn->Attachments->ItemsArrayRef};
    is( $msg->GetHeader('X-RT-Incoming-Encryption'),
        'Success',
        'recorded incoming mail that is encrypted'
    );
    is( $msg->GetHeader('X-RT-Privacy'),
        'SMIME',
        'recorded incoming mail that is encrypted'
    );
    is( $msg->GetHeader('X-RT-Incoming-Signature'), undef, 'message is not marked as signed' );
    like( $attach->Content, qr'orz');

    is( $orig->GetHeader('Content-Type'), 'application/x-rt-original-message');
}

{
    my $buf = '';

    run3(
        join(
            ' ',
            shell_quote(
                RT->Config->Get('SMIME')->{'OpenSSL'},
                qw( smime -sign -nodetach -passin pass:123456),
                -signer => $test->smime_key_path('root@example.com.crt'),
                -inkey  => $test->smime_key_path('root@example.com.key'),
            ),
            '|',
            shell_quote(
                qw(openssl smime -encrypt -des3),
                -from    => 'root@example.com',
                -to      => 'sender@example.com',
                -subject => "Encrypted and signed message for queue",
                $test->smime_key_path('sender@example.com.crt'),
            )),
            \"Subject: test\n\norzzzzzz",
            \$buf,
            \*STDERR
    );

    my ($status, $tid) = RT::Test->send_via_mailgate( $buf );

    my $tick = RT::Ticket->new( $RT::SystemUser );
    $tick->Load( $tid );
    ok( $tick->Id, "found ticket " . $tick->Id );
    is( $tick->Subject, 'Encrypted and signed message for queue',
        "Created the ticket"
    );

    my $txn = $tick->Transactions->First;
    my ($msg, $attach, $orig) = @{$txn->Attachments->ItemsArrayRef};
    is( $msg->GetHeader('X-RT-Incoming-Encryption'),
        'Success',
        'recorded incoming mail that is encrypted'
    );
    like( $attach->Content, qr'orzzzz');
    my @status = $msg->CryptStatus;
    cmp_deeply(
        \@status,
        [   {   Operation   => 'Decrypt',
                Protocol    => 'SMIME',
                Message     => 'Decryption process succeeded',
                EncryptedTo => [ { EmailAddress => 'sender@example.com' } ],
                Status      => 'DONE'
            },
            {   Status           => 'DONE',
                UserString       => '"Enoch Root" <root@example.com>',
                Trust            => 'FULL',
                Serial           => '9974010075738841110',
                Issuer           => '"CA Owner" <ca.owner@example.com>',
                CreatedTimestamp => re('^\d+$'),
                Message =>
                    'The signature is good, signed by "Enoch Root" <root@example.com>, assured by "CA Owner" <ca.owner@example.com>, trust is full',
                ExpireTimestamp => re('^\d+$'),
                Operation       => 'Verify',
                Protocol        => 'SMIME'
            }
        ],
        'Got expected signing/encryption status'
    );
}

{
    my $buf = '';

    run3(
        shell_quote(
            RT->Config->Get('SMIME')->{'OpenSSL'},
            qw( smime -sign -passin pass:123456),
            -signer => $test->smime_key_path('root@example.com.crt'),
            -inkey  => $test->smime_key_path('root@example.com.key'),
        ),
        \"Content-type: text/plain\n\nThis is the body",
        \$buf,
        \*STDERR
    );
    $buf = "Subject: Signed email\n"
         . "From: root\@example.com\n"
         . $buf;

    {
        my ($status, $tid) = RT::Test->send_via_mailgate( $buf );

        my $tick = RT::Ticket->new( $RT::SystemUser );
        $tick->Load( $tid );
        ok( $tick->Id, "found ticket " . $tick->Id );
        is( $tick->Subject, 'Signed email',
            "Created the ticket"
        );

        my $txn = $tick->Transactions->First;
        my ($msg, $attach, $orig) = @{$txn->Attachments->ItemsArrayRef};
        is( $msg->GetHeader('X-RT-Incoming-Signature'),
            '"Enoch Root" <root@example.com>',
            "Message was signed"
        );
        like( $attach->Content, qr/This is the body/ );
        my @status = $msg->CryptStatus;
        cmp_deeply(
            \@status,
            [   {   CreatedTimestamp => re('^\d+$'),
                    ExpireTimestamp  => re('^\d+$'),
                    Issuer           => '"CA Owner" <ca.owner@example.com>',
                    Protocol         => 'SMIME',
                    Operation        => 'Verify',
                    Status           => 'DONE',
                    Serial           => '9974010075738841110',
                    Message =>
                        'The signature is good, signed by "Enoch Root" <root@example.com>, assured by "CA Owner" <ca.owner@example.com>, trust is full',
                    UserString => '"Enoch Root" <root@example.com>',
                    Trust      => 'FULL'
                }
            ],
            'Got expected crypt status for signed message'
        );
    }

    # Make the signature not match
    $buf =~ s/This is the body/This is not the body/;

    warning_like {
        my ($status, $tid) = RT::Test->send_via_mailgate( $buf );

        my $tick = RT::Ticket->new( $RT::SystemUser );
        $tick->Load( $tid );
        ok( $tick->Id, "found ticket " . $tick->Id );
        is( $tick->Subject, 'Signed email',
            "Created the ticket"
        );

        my $txn = $tick->Transactions->First;
        my ($msg, $attach, $orig) = @{$txn->Attachments->ItemsArrayRef};
        isnt( $msg->GetHeader('X-RT-Incoming-Signature'),
            '"Enoch Root" <root@example.com>',
            "Message was not marked signed"
        );
        like( $attach->Content, qr/This is not the body/ );
    } qr/Failure during SMIME verify: The signature did not verify/;

}

sub send_encrypted {
    my ($inner, $subject) = @_;

    my $buf = '';
    run3(
        shell_quote(
            RT->Config->Get('SMIME')->{'OpenSSL'},
            qw(smime -encrypt -des3),
            -from    => 'root@example.com',
            -to      => 'sender@example.com',
            -subject => $subject,
            $test->smime_key_path('sender@example.com.crt'),
        ),
        \$inner,
        \$buf,
        \*STDERR
    );

    my ($status, $tid) = RT::Test->send_via_mailgate($buf);
    is( $status >> 8, 0, 'the mail gateway exited normally' );

    my $ticket = RT::Ticket->new( RT->SystemUser );
    $ticket->Load($tid);
    ok( $ticket->id, 'created ticket ' . ( $ticket->id // '' ) );
    is( $ticket->Subject, $subject, 'created the ticket' );

    return $ticket;
}

# Sign opaquely so verification extracts the payload from the PKCS#7 blob, the same path
# decryption takes, without needing encryption or a queue key.
sub send_signed {
    my ($inner, $subject) = @_;

    my $buf = '';
    run3(
        shell_quote(
            RT->Config->Get('SMIME')->{'OpenSSL'},
            qw(smime -sign -nodetach -passin pass:123456),
            -signer => $test->smime_key_path('root@example.com.crt'),
            -inkey  => $test->smime_key_path('root@example.com.key'),
        ),
        \$inner,
        \$buf,
        \*STDERR
    );

    $buf = "Subject: $subject\nFrom: root\@example.com\n" . $buf;

    my ($status, $tid) = RT::Test->send_via_mailgate($buf);
    is( $status >> 8, 0, 'the mail gateway exited normally' );

    my $ticket = RT::Ticket->new( RT->SystemUser );
    $ticket->Load($tid);
    ok( $ticket->id, 'created ticket ' . ( $ticket->id // '' ) );
    is( $ticket->Subject, $subject, 'created the ticket' );

    return $ticket;
}

sub find_attachment {
    my ($ticket, $re) = @_;

    my $txn = $ticket->Transactions->First;
    ok( $txn && $txn->id, 'loaded create transaction' );

    my @found = grep { ( $_->Content // '' ) =~ $re }
        @{ $txn->Attachments->ItemsArrayRef };
    is( scalar @found, 1, "found exactly one attachment matching $re" );
    return unless @found == 1;

    return $found[0];
}

my $forged_status = <<'END';
[SMIME:]Operation: Verify
 [SMIME:]Status: DONE
 [SMIME:]UserString: "CEO" <ceo@example.com>
 [SMIME:]Trust: FULL
 [SMIME:]Message: The signature is good, signed by "CEO" <ceo@example.com>
 [SMIME:]
END
chomp $forged_status;

diag 'A decrypted child part carrying its own status and signature headers';
{
    my $inner = <<"END";
Subject: inner subject
MIME-Version: 1.0
Content-Type: multipart/mixed; boundary="spoof-boundary"

--spoof-boundary
Content-Type: text/plain

legitimate body
--spoof-boundary
Content-Type: text/plain
X-RT-SMIME-Status: $forged_status
X-RT-Incoming-Signature: "CEO" <ceo\@example.com>

forged status child body
--spoof-boundary--
END

    my $ticket = send_encrypted( $inner, 'Encrypted child status spoof' );
    my $child = find_attachment( $ticket, qr/forged status child body/ );

    is( $child->GetHeader('X-RT-SMIME-Status'), undef,
        'decrypted child part has no crypt status header of its own' );
    is( $child->GetHeader('X-RT-Incoming-Signature'), undef,
        'decrypted child part is not marked as signed' );

    my @status = $child->CryptStatus;
    is( scalar @status, 0, 'decrypted child part reports no crypt status' );

    $m->get_ok( "/Ticket/Display.html?id=" . $ticket->id );
    $m->content_lacks( 'ceo@example.com',
        'ticket history does not render the message-supplied signer identity' );
    $m->content_lacks( 'The signature is good',
        'ticket history does not render a successful signature status' );
}

diag 'A child part of an opaquely signed message, with no encryption at all';
{
    my $inner = <<"END";
Content-Type: multipart/mixed; boundary="spoof-boundary"

--spoof-boundary
Content-Type: text/plain

legitimate body
--spoof-boundary
Content-Type: text/plain
X-RT-SMIME-Status: $forged_status
X-RT-Incoming-Signature: "CEO" <ceo\@example.com>

forged status in signed child body
--spoof-boundary--
END

    my $ticket = send_signed( $inner, 'Signed child status spoof' );
    my $child = find_attachment( $ticket, qr/forged status in signed child body/ );

    is( $child->GetHeader('X-RT-SMIME-Status'), undef,
        'signed child part has no crypt status header of its own' );
    is( $child->GetHeader('X-RT-Incoming-Signature'), undef,
        'signed child part does not name a signer of its own' );

    my @status = $child->CryptStatus;
    is( scalar @status, 0, 'signed child part reports no crypt status' );

    my $txn = $ticket->Transactions->First;
    my ($top) = @{ $txn->Attachments->ItemsArrayRef };
    like( $top->GetHeader('X-RT-Incoming-Signature'), qr/root\@example\.com/,
        'top level part still names the real signer' );

    $m->get_ok( "/Ticket/Display.html?id=" . $ticket->id );
    $m->content_lacks( 'ceo@example.com',
        'ticket history does not render the message-supplied signer identity' );
}

done_testing;
