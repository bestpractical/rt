use strict;
use warnings;

use RT::Test::Crypt SMIME=>1, tests => undef;
my $test = 'RT::Test::Crypt';

use File::Spec;
use IPC::Run3 'run3';
use String::ShellQuote 'shell_quote';
use RT::Tickets;
use Test::Warn;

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

my $send_mail = sub {
    my %args = ( CAPath => undef, AcceptUntrustedCAs => undef, @_ );

    RT->Config->Get('SMIME')->{$_} = $args{$_} for keys %args;

    my ($status, $tid) = RT::Test->send_via_mailgate( $buf );

    my $tick = RT::Ticket->new( $RT::SystemUser );
    $tick->Load( $tid );
    ok( $tick->Id, "found ticket " . $tick->Id );
    is( $tick->Subject, 'Signed email',
        "Created the ticket"
    );

    my $txn = $tick->Transactions->First;
    my ($msg, $attach, $orig) = @{$txn->Attachments->ItemsArrayRef};

    ($status) = RT::Crypt->ParseStatus(
        Protocol => 'SMIME',
        Status => $msg->GetHeader('X-RT-SMIME-Status')
    );

    return ($msg, $status);
};

# Test with no CA path; should not be marked as signed
warning_like {
    my ($msg, $status) = $send_mail->( CAPath => undef );
    is( $msg->GetHeader('X-RT-Incoming-Signature'),
        undef,
        "Message was not marked as signed"
    );

    is($status->{Operation}, "Verify", "Found the Verify operation");
    is($status->{Status}, "BAD", "Verify was a failure");
    is($status->{Trust}, "NONE", "Noted the no trust level");
    like($status->{Message}, qr/not trusted/, "Verify was a failure");
} qr/Failure during SMIME verify: The signing CA was not trusted/;

# Test with the correct CA path; marked as signed, trusted
{
    my ($msg, $status) = $send_mail->( CAPath => $test->smime_key_path . "/demoCA/cacert.pem" );
    is( $msg->GetHeader('X-RT-Incoming-Signature'),
        '"Enoch Root" <root@example.com>', "Message is signed" );

    is($status->{Operation}, "Verify", "Found the Verify operation");
    is($status->{Status}, "DONE", "Verify was a success");
    is($status->{Trust}, "FULL", "Noted the full trust level");
}

# Test with the other CA
warning_like {
    my ($msg, $status) = $send_mail->( CAPath => $test->smime_key_path . "/otherCA/cacert.pem" );
    is( $msg->GetHeader('X-RT-Incoming-Signature'),
        undef,
        "Message was not marked as signed"
    );

    is($status->{Operation}, "Verify", "Found the Verify operation");
    is($status->{Status}, "BAD", "Verify was a failure");
    is($status->{Trust}, "NONE", "Noted the no trust level");
    like($status->{Message}, qr/not trusted/, "Verify was a failure");
} qr/Failure during SMIME verify: The signing CA was not trusted/;

# Other CA, but allow all CAs
{
    my ($msg, $status) = $send_mail->( CAPath => $test->smime_key_path . "/otherCA/cacert.pem", AcceptUntrustedCAs => 1 );
    is( $msg->GetHeader('X-RT-Incoming-Signature'),
        '"Enoch Root" <root@example.com>',
        "Message was marked as signed"
    );

    is($status->{Operation}, "Verify", "Found the Verify operation");
    is($status->{Status}, "DONE", "Verify was a success");
    is($status->{Trust}, "NONE", "Noted the no trust level");
}

# No CA path, but allow all CAs
{
    my ($msg, $status) = $send_mail->( CAPath => undef, AcceptUntrustedCAs => 1 );
    is( $msg->GetHeader('X-RT-Incoming-Signature'),
        '"Enoch Root" <root@example.com>',
        "Message was marked as signed"
    );

    is($status->{Operation}, "Verify", "Found the Verify operation");
    is($status->{Status}, "DONE", "Verify was a success");
    is($status->{Trust}, "UNKNOWN", "Noted the no trust level");
}

my $openssl = RT->Config->Get('SMIME')->{'OpenSSL'};

my $certs = File::Spec->catdir( RT::Test->temp_directory, 'certs' );
mkdir $certs or die "Could not create $certs: $!";

diag 'A certificate whose subject has neither CN nor emailAddress is rejected';
{
    my $cert = File::Spec->catfile( $certs, 'no-identity.crt' );
    my $key  = File::Spec->catfile( $certs, 'no-identity.key' );

    my ( $out, $err );
    run3(
        [   $openssl, qw(req -x509 -nodes -days 36500 -newkey rsa:2048),
            -keyout => $key,
            -out    => $cert,
            -subj   => '/C=AU/ST=Some-State/O=Self Signed Widgits Pty Ltd',
        ],
        \undef, \$out, \$err,
    );
    is( $?, 0, 'generated the certificate' ) or diag $err;

    my $signed;
    run3(
        [ $openssl, qw(smime -sign), -signer => $cert, -inkey => $key ],
        \"Content-type: text/plain\n\nThis is the body",
        \$signed, \$err,
    );
    is( $?, 0, 'signed a message with the certificate' ) or diag $err;

    # $send_mail sends $buf
    $buf = "Subject: Signed email\nFrom: root\@example.com\n" . $signed;

    warning_like {
        my ( $msg, $status ) = $send_mail->();

        is( $msg->GetHeader('X-RT-Incoming-Signature'), undef, 'message was not marked as signed' );

        is( $status->{Operation}, 'Verify', 'found the Verify operation' );
        is( $status->{Status},    'BAD',    'Verify was a failure' );
        is( $status->{Trust},     'NONE',   'noted the no trust level' );
        like( $status->{Message}, qr/not trusted/, 'reported the untrusted CA' );
    } qr/Failure during SMIME verify: The signing CA was not trusted/;
}

done_testing;
