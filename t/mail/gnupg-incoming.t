use strict;
use warnings;

my $homedir;
BEGIN {
    require RT::Test::Crypt;
    $homedir = RT::Test::Crypt::new_homedir(
        RT::Test::get_abs_relocatable_dir( File::Spec->updir(), qw/data gnupg keyrings/ ) ),
}

use RT::Test::Crypt
  GnuPG         => 1,
  tests         => undef,
  actual_server => 1,
  gnupg_options => {
    passphrase => 'rt-test',
    homedir    => $homedir,
  };

use Test::Deep;

use String::ShellQuote 'shell_quote';
use IPC::Run3 'run3';
use MIME::Base64;

my ($baseurl, $m) = RT::Test->started_ok;

# configure key for General queue
ok( $m->login, 'we did log in' );
$m->get( $baseurl.'/Admin/Queues/');
$m->follow_link_ok( {text => 'General'} );
$m->submit_form( form_number => 3,
                 fields      => { CorrespondAddress => 'general@example.com' }, button => 'Submit' );
$m->content_like(qr/general\@example.com.* - never/, 'has key info.');

ok(my $user = RT::User->new(RT->SystemUser));
ok($user->Load('root'), "Loaded user 'root'");
$user->SetEmailAddress('recipient@example.com');

# test simple mail.  supposedly this should fail when
# 1. the queue requires signature
# 2. the from is not what the key is associated with
my $mail = RT::Test->open_mailgate_ok($baseurl);
print $mail <<EOF;
From: recipient\@example.com
To: general\@$RT::rtname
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
    like( $txn->Attachments->First->Content, qr/Blah/);
    my ($msg) = @{ $txn->Attachments->ItemsArrayRef };
    my @status = $msg->CryptStatus;
    cmp_deeply( \@status, [], 'Got empty array for unsigned/unencrypted attachment' );
}

# test for signed mail
my $buf = '';

run3(
    shell_quote(
        qw(gpg --batch --no-tty --armor --sign),
        '--default-key' => 'recipient@example.com',
        '--homedir'     => $homedir,
        '--passphrase'  => 'recipient',
        '--no-permission-warning',
    ),
    \"fnord\r\n",
    \$buf,
    \*STDOUT
);

$mail = RT::Test->open_mailgate_ok($baseurl);
print $mail <<"EOF";
From: recipient\@example.com
To: general\@$RT::rtname
Subject: signed message for queue

$buf
EOF
RT::Test->close_mailgate_ok($mail);

{
    my $tick = RT::Test->last_ticket;
    is( $tick->Subject, 'signed message for queue',
        "Created the ticket"
    );

    my $txn = $tick->Transactions->First;
    my ($msg, $attach) = @{$txn->Attachments->ItemsArrayRef};

    is( $msg->GetHeader('X-RT-Incoming-Encryption'),
        'Not encrypted',
        'recorded incoming mail that is encrypted'
    );
    # test for some kind of PGP-Signed-By: Header
    like( $attach->Content, qr/fnord/);

    my @status = $msg->CryptStatus;
    cmp_deeply(
        \@status,
        [   {   'Protocol'       => 'GnuPG',
                'Reserved'       => re('^\d+$'),
                'Version'        => '4',
                'CreationDate'   => re('^\d{4}-\d{2}-\d{2}$'),
                'Other'          => undef,
                'HashAlgo'       => '2',
                'HashAlgoName'   => 'SHA-1',
                'PubkeyAlgo'     => '17',
                'PubkeyAlgoName' => 'DSA',
                'Fingerprint'    => '7232A3C60F796865796370A54855ED8893EB9DE7',
                'Status'         => 'DONE',
                'Key'            => '4855ED8893EB9DE7',
                'UserString'     => 'Test User <recipient@example.com>',
                'Operation'      => 'Verify',
                'Message' =>
                    'The signature is good, signed by Test User <recipient@example.com>, trust level is ultimate',
                'ExpireTimestamp' => '0',
                'Class'           => '00',
                'Timestamp'       => re('^\d+$'),
                'Trust'           => 'ULTIMATE',
                'Keyword'         => 'GOODSIG',
                'PKFingerprint'   => '7232A3C60F796865796370A54855ED8893EB9DE7'
            }
        ],
        'Got expected crypt status'
    );
}

# test for clear-signed mail
$buf = '';

run3(
    shell_quote(
        qw(gpg --batch --no-tty --armor --sign --clearsign),
        '--default-key' => 'recipient@example.com',
        '--homedir'     => $homedir,
        '--passphrase'  => 'recipient',
        '--no-permission-warning',
    ),
    \"clearfnord\r\n",
    \$buf,
    \*STDOUT
);

$mail = RT::Test->open_mailgate_ok($baseurl);
print $mail <<"EOF";
From: recipient\@example.com
To: general\@$RT::rtname
Subject: signed message for queue

$buf
EOF
RT::Test->close_mailgate_ok($mail);

{
    my $tick = RT::Test->last_ticket;
    is( $tick->Subject, 'signed message for queue',
        "Created the ticket"
    );

    my $txn = $tick->Transactions->First;
    my ($msg, $attach) = @{$txn->Attachments->ItemsArrayRef};
    is( $msg->GetHeader('X-RT-Incoming-Encryption'),
        'Not encrypted',
        'recorded incoming mail that is encrypted'
    );
    # test for some kind of PGP-Signed-By: Header
    like( $attach->Content, qr/clearfnord/);
}

# test for signed and encrypted mail
$buf = '';

run3(
    shell_quote(
        qw(gpg --batch --no-tty --encrypt --armor --sign),
        '--recipient'   => 'general@example.com',
        '--default-key' => 'recipient@example.com',
        '--homedir'     => $homedir,
        '--passphrase'  => 'recipient',
        '--no-permission-warning',
    ),
    \"orzzzzzz\r\n",
    \$buf,
    \*STDOUT
);

$mail = RT::Test->open_mailgate_ok($baseurl);
print $mail <<"EOF";
From: recipient\@example.com
To: general\@$RT::rtname
Subject: Encrypted message for queue

$buf
EOF
RT::Test->close_mailgate_ok($mail);

{
    my $tick = RT::Test->last_ticket;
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
        'GnuPG',
        'recorded incoming mail that is encrypted'
    );
    like( $attach->Content, qr/orz/);

    is( $orig->GetHeader('Content-Type'), 'application/x-rt-original-message');
    ok(index($orig->Content, $buf) != -1, 'found original msg');
}


# test that if it gets base64 transfer-encoded, we still get the content out
$buf = encode_base64($buf);
$mail = RT::Test->open_mailgate_ok($baseurl);
print $mail <<"EOF";
From: recipient\@example.com
To: general\@$RT::rtname
Content-transfer-encoding: base64
Subject: Encrypted message for queue

$buf
EOF
RT::Test->close_mailgate_ok($mail);

{
    my $tick = RT::Test->last_ticket;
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
        'GnuPG',
        'recorded incoming mail that is encrypted'
    );
    like( $attach->Content, qr/orz/);

    is( $orig->GetHeader('Content-Type'), 'application/x-rt-original-message');
    ok(index($orig->Content, $buf) != -1, 'found original msg');
}

# test for signed mail by other key
$buf = '';

run3(
    shell_quote(
        qw(gpg --batch --no-tty --armor --sign),
        '--default-key' => 'rt@example.com',
        '--homedir'     => $homedir,
        '--passphrase'  => 'test',
        '--no-permission-warning',
    ),
    \"alright\r\n",
    \$buf,
    \*STDOUT
);

$mail = RT::Test->open_mailgate_ok($baseurl);
print $mail <<"EOF";
From: recipient\@example.com
To: general\@$RT::rtname
Subject: signed message for queue

$buf
EOF
RT::Test->close_mailgate_ok($mail);

{
    my $tick = RT::Test->last_ticket;
    my $txn = $tick->Transactions->First;
    my ($msg, $attach) = @{$txn->Attachments->ItemsArrayRef};
    # XXX: in this case, which credential should we be using?
    is( $msg->GetHeader('X-RT-Incoming-Signature'),
        'Test User <rt@example.com>',
        'recorded incoming mail signed by others'
    );
}

# test for encrypted mail with key not associated to the queue
$buf = '';

run3(
    shell_quote(
        qw(gpg --batch --no-tty --armor --encrypt),
        '--recipient'   => 'random@localhost',
        '--homedir'     => $homedir,
        '--no-permission-warning',
    ),
    \"should not be there either\r\n",
    \$buf,
    \*STDOUT
);

$mail = RT::Test->open_mailgate_ok($baseurl);
print $mail <<"EOF";
From: recipient\@example.com
To: general\@$RT::rtname
Subject: encrypted message for queue

$buf
EOF
RT::Test->close_mailgate_ok($mail);

{
    my $tick = RT::Test->last_ticket;
    my $txn = $tick->Transactions->First;
    my ($msg, $attach) = @{$txn->Attachments->ItemsArrayRef};
    
    TODO:
    {
        local $TODO = "this test requires keys associated with queues";
        unlike( $attach->Content, qr/should not be there either/);
    }
}

# test for badly encrypted mail
{
$buf = '';

run3(
    shell_quote(
        qw(gpg --batch --no-tty --armor --encrypt),
        '--recipient'   => 'rt@example.com',
        '--homedir'     => $homedir,
        '--no-permission-warning',
    ),
    \"really should not be there either\r\n",
    \$buf,
    \*STDOUT
);

$buf =~ s/PGP MESSAGE/SCREWED UP/g;

RT::Test->fetch_caught_mails;

$mail = RT::Test->open_mailgate_ok($baseurl);
print $mail <<"EOF";
From: recipient\@example.com
To: general\@$RT::rtname
Subject: encrypted message for queue

$buf
EOF
RT::Test->close_mailgate_ok($mail);
my @mail = RT::Test->fetch_caught_mails;
is(@mail, 1, 'caught outgoing mail.');
}

{
    my $tick = RT::Test->last_ticket;
    my $txn = $tick->Transactions->First;
    my ($msg, $attach) = @{$txn->Attachments->ItemsArrayRef};
    unlike( ($attach ? $attach->Content : ''), qr/really should not be there either/);
}


# test that if it gets base64 transfer-encoded long mail then it doesn't hang
{
    local $SIG{ALRM} = sub {
        ok 0, "timed out, web server is probably in deadlock";
        exit;
    };
    alarm 30;
    $buf = encode_base64('a'x(250*1024));
    $mail = RT::Test->open_mailgate_ok($baseurl);
    print $mail <<"EOF";
From: recipient\@example.com
To: general\@$RT::rtname
Content-transfer-encoding: base64
Subject: Long not encrypted message for queue

$buf
EOF
    RT::Test->close_mailgate_ok($mail);
    alarm 0;

    my $tick = RT::Test->last_ticket;
    is( $tick->Subject, 'Long not encrypted message for queue',
        "Created the ticket"
    );
    my $content = $tick->Transactions->First->Content;
    like $content, qr/a{1024,}/, 'content is not lost';
}

my $queue = RT::Test->load_or_create_queue(
    Name              => 'General',
    CorrespondAddress => 'general@example.com',
    CommentAddress    => 'general@example.com',
);
ok( $queue && $queue->id, 'loaded or created queue' );

# RFC3156 multipart/encrypted is the GnuPG format whose decryption installs fresh parts into
# the message.
sub send_encrypted {
    my ($inner, $subject) = @_;

    my $blob = '';
    run3(
        shell_quote(
            qw(gpg --batch --no-tty --encrypt --armor),
            '--recipient'             => 'general@example.com',
            '--homedir'               => $homedir,
            '--no-permission-warning',
        ),
        \$inner,
        \$blob,
        \*STDERR
    );
    ok( length $blob, 'gpg produced an encrypted blob' );

    my $mail = <<"END";
From: recipient\@example.com
To: general\@example.com
Subject: $subject
MIME-Version: 1.0
Content-Type: multipart/encrypted; protocol="application/pgp-encrypted";
\tboundary="rfc3156-boundary"

--rfc3156-boundary
Content-Type: application/pgp-encrypted
Content-Disposition: attachment

Version: 1

--rfc3156-boundary
Content-Type: application/octet-stream
Content-Disposition: inline; filename="msg.asc"

$blob
--rfc3156-boundary--
END

    my ($status, $tid) = RT::Test->send_via_mailgate($mail);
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

diag 'A decrypted child part carrying its own X-RT-GnuPG-Status header';
{
    my $inner = <<"END";
Content-Type: multipart/mixed; boundary="spoof-boundary"

--spoof-boundary
Content-Type: text/plain

legitimate body
--spoof-boundary
Content-Type: text/plain
X-RT-GnuPG-Status: [GNUPG:] GOODSIG DEADBEEFDEADBEEF "CEO" <ceo\@example.com>
 [GNUPG:] TRUST_ULTIMATE
X-RT-Incoming-Signature: "CEO" <ceo\@example.com>

forged status child body
--spoof-boundary--
END

    my $ticket = send_encrypted( $inner, 'GnuPG child status spoof' );
    my $child = find_attachment( $ticket, qr/forged status child body/ );

    is( $child->GetHeader('X-RT-GnuPG-Status'), undef,
        'decrypted child part has no crypt status header of its own' );
    is( $child->GetHeader('X-RT-Incoming-Signature'), undef,
        'decrypted child part does not name a signer of its own' );

    my @status = $child->CryptStatus;
    is( scalar @status, 0, 'decrypted child part reports no crypt status' );

    $m->get_ok( "/Ticket/Display.html?id=" . $ticket->id );
    $m->content_lacks( 'ceo@example.com',
        'ticket history does not render the message-supplied signer identity' );
    $m->content_lacks( 'The signature is good',
        'ticket history does not render a successful signature status' );
}

done_testing;
