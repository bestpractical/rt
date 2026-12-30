use strict;
use warnings;
use RT::Test tests => undef;
use Test::Warn;

eval { require RT::MFA::TOTP; 1; } or do {
    plan skip_all => 'Unable to test without RT::MFA::TOTP';
};

diag 'TOTPEnrolled column exists and defaults to 0';
{
    my $user = RT::Test->load_or_create_user(
        Name     => 'totp_col_test',
        Password => 'password',
    );
    ok( $user->Id, 'Created test user' );
    is( $user->TOTPEnrolled,        0,  'TOTPEnrolled defaults to 0' );
    is( $user->TOTPSecretDecrypted, '', 'TOTPSecret is empty by default' );
}

diag 'SetTOTPEnrolled and SetTOTPSecret work';
{
    my $user = RT::Test->load_or_create_user(
        Name     => 'totp_set_test',
        Password => 'password',
    );
    my ( $ok, $msg ) = $user->SetTOTPEnrolled(1);
    ok( $ok, "SetTOTPEnrolled succeeded: $msg" );
    is( $user->TOTPEnrolled, 1, 'TOTPEnrolled is now 1' );

    ( $ok, $msg ) = $user->SetTOTPSecret('JBSWY3DPEHPK3PXP');
    ok( $ok, "SetTOTPSecret succeeded: $msg" );
    like(
        $user->__Value('TOTPSecret'),
        qr/^gcm:[0-9a-f]+:[0-9a-f]+:[0-9a-f]+$/,
        'TOTPSecret is stored encrypted with AES-256-GCM'
    );
    is( $user->TOTPSecretDecrypted, 'JBSWY3DPEHPK3PXP', 'TOTPSecretDecrypted returns plaintext' );
}

diag '_DecryptTOTPSecret uses an explicit key and logs only for the configured key';
{
    my $user       = RT::Test->load_or_create_user( Name => 'totp_key_test' );
    my $configured = RT->Config->Get('SecretKey');

    RT->Config->Set( SecretKey => 'explicit-key' );
    my ( $ok, $msg ) = $user->SetTOTPSecret('JBSWY3DPEHPK3PXP');
    RT->Config->Set( SecretKey => $configured );
    ok( $ok, "Enrolled under a non-configured key: $msg" );

    my $raw = $user->__Value('TOTPSecret');
    is( $user->_DecryptTOTPSecret( $raw, 'explicit-key' ), 'JBSWY3DPEHPK3PXP', 'Decrypts with the key passed in' );

    warnings_are {
        is( $user->_DecryptTOTPSecret( $raw, 'wrong-key' ), '', 'Wrong explicit key returns empty string' );
    }
    [], 'Wrong explicit key logs nothing';

    warning_like {
        is( $user->_DecryptTOTPSecret($raw), '', 'Configured key returns empty string' );
    }
    qr/Failed to decrypt TOTP secret for user #@{[ $user->Id ]}: SecretKey may have changed/,
        'Wrong configured key logs an error';

    ( $ok, $msg ) = $user->ClearTOTPEnrollment;
    ok( $ok, "Cleared enrollment: $msg" );
}

diag 'GenerateSecret returns a valid base32 string';
{
    my $secret = RT::MFA::TOTP->GenerateSecret;
    ok( $secret, 'GenerateSecret returns a value' );
    like( $secret, qr/^[A-Z2-7]+=*$/, 'Secret is valid base32' );
    ok( length($secret) >= 16, 'Secret is at least 16 chars' );
}

diag 'QRCodeURI returns an otpauth:// URI';
{
    my $user = RT::Test->load_or_create_user(
        Name         => 'totp_qr_test',
        EmailAddress => 'totp_qr@example.com',
        Password     => 'password',
    );
    my $uri = RT::MFA::TOTP->QRCodeURI(
        Secret => 'JBSWY3DPEHPK3PXP',
        User   => $user,
    );
    like( $uri, qr{^otpauth://totp/},        'QRCodeURI returns otpauth URI' );
    like( $uri, qr{secret=JBSWY3DPEHPK3PXP}, 'URI contains the secret' );
}

diag 'QRCodeSVG returns inline SVG markup';
{
    my $user = RT::Test->load_or_create_user(
        Name         => 'totp_qr2_test',
        EmailAddress => 'totp_qr2@example.com',
        Password     => 'password',
    );
    my $svg = RT::MFA::TOTP->QRCodeSVG(
        Secret => 'JBSWY3DPEHPK3PXP',
        User   => $user,
    );
    like( $svg, qr{^<svg\b[^>]*>}, 'QRCodeSVG returns an <svg> element' );
    like( $svg, qr{</svg>$},       'QRCodeSVG is a complete SVG document' );
    like( $svg, qr{<rect\b},       'SVG contains module rects' );
}

diag 'VerifyCode accepts a valid code and rejects an invalid one';
{
    my $secret = 'JBSWY3DPEHPK3PXP';
    my $auth   = Auth::GoogleAuth->new( { secret32 => $secret } );
    my $code   = $auth->code;

    ok( RT::MFA::TOTP->VerifyCode(
            Secret => $secret,
            Code   => $code,
            Drift  => 0,
        ),
        'VerifyCode accepts current valid code'
      );

    ok( !RT::MFA::TOTP->VerifyCode(
            Secret => $secret,
            Code   => '000000',
            Drift  => 0,
        ),
        'VerifyCode rejects obviously wrong code'
      );
}

diag 'VerifyCode respects Drift';
{
    my $secret = 'JBSWY3DPEHPK3PXP';
    my $auth   = Auth::GoogleAuth->new( { secret32 => $secret } );

    # 2 windows back, or 3 if a window boundary passes before VerifyCode runs
    my $old_code = $auth->code( undef, time() - 60 );

    ok( RT::MFA::TOTP->VerifyCode(
            Secret => $secret,
            Code   => $old_code,
            Drift  => 3,
        ),
        'VerifyCode accepts code within Drift'
      );

    ok( !RT::MFA::TOTP->VerifyCode(
            Secret => $secret,
            Code   => $old_code,
            Drift  => 0,
        ),
        'VerifyCode rejects code outside Drift'
      );
}

diag 'EffectiveMFAPolicy falls back to global config';
{
    my $user = RT::Test->load_or_create_user(
        Name     => 'totp_policy_test',
        Password => 'password',
    );

    # No group policies set; global default is Off with Drift 0
    my $policy = $user->EffectiveMFAPolicy;
    is( $policy->{Mode},  'Off', 'Default mode is Off' );
    is( $policy->{Drift}, 0,     'Default Drift is 0' );
}

diag 'EffectiveMFAPolicy uses most restrictive group policy';
{
    my $user = RT::Test->load_or_create_user(
        Name     => 'totp_policy_merge',
        Password => 'password',
    );

    my $group_opt = RT::Test->load_or_create_group('mfa_optional_group');
    $group_opt->SetMFAPolicy( Mode => 'Optional', Drift => 1 );
    $group_opt->AddMember( $user->PrincipalId );

    my $group_req = RT::Test->load_or_create_group('mfa_required_group');
    $group_req->SetMFAPolicy( Mode => 'Required', Drift => 0 );
    $group_req->AddMember( $user->PrincipalId );

    my $policy = $user->EffectiveMFAPolicy;
    is( $policy->{Mode},  'Required', 'Required beats Optional' );
    is( $policy->{Drift}, 0,          'Minimum Drift wins (0 < 1)' );

    # Disable the Required group; only the Optional group's policy should remain.
    $group_req->SetDisabled(1);
    $policy = $user->EffectiveMFAPolicy;
    is( $policy->{Mode},  'Optional', 'Disabled group policy is excluded from merge' );
    is( $policy->{Drift}, 1,          'Drift comes from the remaining enabled group' );
    $group_req->SetDisabled(0);
}

diag 'ClearTOTPEnrollment clears both columns';
{
    my $user = RT::Test->load_or_create_user(
        Name     => 'totp_clear_test',
        Password => 'password',
    );
    $user->SetTOTPSecret('JBSWY3DPEHPK3PXP');
    $user->SetTOTPEnrolled(1);
    is( $user->TOTPEnrolled,        1,                  'TOTPEnrolled is 1 before clear' );
    is( $user->TOTPSecretDecrypted, 'JBSWY3DPEHPK3PXP', 'TOTPSecret set before clear' );

    my ( $ok, $msg ) = $user->ClearTOTPEnrollment;
    ok( $ok, "ClearTOTPEnrollment succeeded: $msg" );
    is( $user->TOTPEnrolled,                0,  'TOTPEnrolled is 0 after clear' );
    is( $user->__Value('TOTPSecret') // '', '', 'TOTPSecret is empty after clear' );
}

diag 'VerifyCode replay protection rejects reused code';
{
    my $user = RT::Test->load_or_create_user(
        Name     => 'totp_replay_test',
        Password => 'password',
    );
    my $secret = 'JBSWY3DPEHPK3PXP';
    $user->SetTOTPSecret($secret);
    $user->SetTOTPEnrolled(1);

    my $auth = Auth::GoogleAuth->new( { secret32 => $secret } );
    my $code = $auth->code;

    ok( RT::MFA::TOTP->VerifyCode(
            Secret => $secret,
            Code   => $code,
            Drift  => 0,
            User   => $user,
        ),
        'First use of code succeeds'
      );

    ok( !RT::MFA::TOTP->VerifyCode(
            Secret => $secret,
            Code   => $code,
            Drift  => 0,
            User   => $user,
        ),
        'Second use of same code is rejected (replay protection)'
      );
}

diag 'ClearTOTPEnrollment clears TOTPLastUsedWindow attribute';
{
    my $user = RT::Test->load_or_create_user(
        Name     => 'totp_clear_window_test',
        Password => 'password',
    );
    my $secret = 'JBSWY3DPEHPK3PXP';
    $user->SetTOTPSecret($secret);
    $user->SetTOTPEnrolled(1);

    my $auth = Auth::GoogleAuth->new( { secret32 => $secret } );
    my $code = $auth->code;

    RT::MFA::TOTP->VerifyCode(
        Secret => $secret,
        Code   => $code,
        Drift  => 0,
        User   => $user,
    );

    my $attr = $user->FirstAttribute('TOTPLastUsedWindow');
    ok( $attr && defined $attr->Content, 'TOTPLastUsedWindow set after verify' );

    $user->ClearTOTPEnrollment;

    $attr = $user->FirstAttribute('TOTPLastUsedWindow');
    ok( !$attr, 'TOTPLastUsedWindow cleared after ClearTOTPEnrollment' );
}

diag 'ValidateMFAResetToken validates token';
{
    my $user = RT::Test->load_or_create_user(
        Name     => 'totp_validate_token_test',
        Password => 'password',
    );
    $user->SetTOTPSecret('JBSWY3DPEHPK3PXP');
    $user->SetTOTPEnrolled(1);

    my $token = $user->CreateMFAResetToken;
    ok( $user->ValidateMFAResetToken( Token  => $token ),  'Current token validates' );
    ok( !$user->ValidateMFAResetToken( Token => 'bogus' ), 'Bogus token rejected' );
    ok( !$user->ValidateMFAResetToken( Token => undef ),   'Undef token rejected' );
}

diag 'CreateMFAResetToken returns a token that changes after enrollment is cleared';
{
    my $user = RT::Test->load_or_create_user(
        Name     => 'totp_token_test',
        Password => 'password',
    );
    $user->SetTOTPSecret('JBSWY3DPEHPK3PXP');
    $user->SetTOTPEnrolled(1);

    my $token1 = $user->CreateMFAResetToken;
    ok( $token1, 'CreateMFAResetToken returns a token' );
    like( $token1, qr/^[0-9a-f]{64}$/, 'Token is a sha256 hex string' );

    $user->ClearTOTPEnrollment;
    my $token2 = $user->CreateMFAResetToken;
    isnt( $token1, $token2, 'Token changes after enrollment is cleared' );
}

# --- Group MFA policy tests ---

my $group = RT::Test->load_or_create_group('mfa_policy_test');

diag 'MFAPolicy returns undef when not set';
{
    is( $group->MFAPolicy, undef, 'MFAPolicy is undef by default' );
}

diag 'SetMFAPolicy stores the policy';
{
    my ( $ok, $msg ) = $group->SetMFAPolicy( Mode => 'Required', Drift => 1 );
    ok( $ok, "SetMFAPolicy succeeded: $msg" );

    my $policy = $group->MFAPolicy;
    ok( $policy, 'MFAPolicy returns a hashref' );
    is( $policy->{Mode},  'Required', 'Mode is Required' );
    is( $policy->{Drift}, 1,          'Drift is 1' );
}

diag 'SetMFAPolicy rejects invalid Mode';
{
    my ( $ok, $msg ) = $group->SetMFAPolicy( Mode => 'Invalid', Drift => 0 );
    ok( !$ok, 'SetMFAPolicy rejects invalid Mode' );
    like( $msg, qr/invalid mode/i, 'Error message mentions invalid mode' );
}

diag 'SetMFAPolicy rejects out-of-range values';
{
    my ( $ok, $msg ) = $group->SetMFAPolicy( Mode => 'Required', Drift => 6 );
    ok( !$ok, 'SetMFAPolicy rejects Drift > 5' );
    like( $msg, qr/drift/i, 'Error message mentions Drift' );

    ( $ok, $msg ) = $group->SetMFAPolicy( Mode => 'Required', Drift => -1 );
    ok( !$ok, 'SetMFAPolicy rejects negative Drift' );
}

diag 'SetMFAPolicy requires AdminGroup right';
{
    my $unpriv_user = RT::Test->load_or_create_user(
        Name     => 'mfa_unpriv',
        Password => 'password',
    );
    my $unpriv_group = RT::Group->new( RT::CurrentUser->new($unpriv_user) );
    $unpriv_group->Load( $group->Id );

    my ( $ok, $msg ) = $unpriv_group->SetMFAPolicy( Mode => 'Off', Drift => 0 );
    ok( !$ok, 'SetMFAPolicy denied without AdminGroup right' );
    like( $msg, qr/permission denied/i, 'Permission denied error' );
}

diag 'ResetMFAPolicy removes the policy';
{
    my ( $ok, $msg ) = $group->ResetMFAPolicy;
    ok( $ok, "ResetMFAPolicy succeeded: $msg" );
    is( $group->MFAPolicy, undef, 'MFAPolicy is undef after reset' );
}

diag 'SetMFAPolicy is a no-op when nothing changed and records transactions otherwise';
{
    my $g = RT::Test->load_or_create_group('MFAPolicyTxnGroup');

    my $count_txns = sub {
        my $txns = $g->Transactions;
        $txns->Limit( FIELD => 'Type',  VALUE => 'Set' );
        $txns->Limit( FIELD => 'Field', VALUE => 'MFAPolicy' );
        return $txns->Count;
    };

    is( $count_txns->(), 0, 'No MFAPolicy transactions yet' );

    my ( $ok, $msg ) = $g->SetMFAPolicy( Mode => 'Optional', Drift => 1 );
    ok( $ok, "First SetMFAPolicy succeeded: $msg" );
    like( $msg, qr/updated/i, 'Message mentions updated on first set' );
    is( $count_txns->(), 1, 'One transaction recorded after first set' );

    ( $ok, $msg ) = $g->SetMFAPolicy( Mode => 'Optional', Drift => 1 );
    ok( $ok, 'Repeated SetMFAPolicy with same values returned ok' );
    like( $msg, qr/Nothing changed/i, 'Message says Nothing changed when no diff' );
    is( $count_txns->(), 1, 'No new transaction when nothing changed' );

    ( $ok, $msg ) = $g->SetMFAPolicy( Mode => 'Required', Drift => 1 );
    ok( $ok, "Changed SetMFAPolicy succeeded: $msg" );
    is( $count_txns->(), 2, 'New transaction recorded on actual change' );

    ( $ok, $msg ) = $g->ResetMFAPolicy;
    ok( $ok, "ResetMFAPolicy succeeded: $msg" );
    like( $msg, qr/reset/i, 'Message mentions reset' );
    is( $count_txns->(), 3, 'Transaction recorded on reset' );

    ( $ok, $msg ) = $g->ResetMFAPolicy;
    ok( $ok, 'ResetMFAPolicy on no-policy returned ok' );
    like( $msg, qr/Nothing changed/i, 'Message says Nothing changed when no policy to reset' );
    is( $count_txns->(), 3, 'No new transaction on redundant reset' );
}

diag 'Default-only MFAPolicy config works for all users';
{
    RT->Config->Set( 'MFAPolicy', { Default => { Mode => 'Required', Drift => 1 } } );

    my $priv_user = RT::Test->load_or_create_user(
        Name       => 'mfa_default_priv',
        Privileged => 1
    );

    my $unpriv_user = RT::Test->load_or_create_user(
        Name       => 'mfa_default_unpriv',
        Privileged => 0
    );

    my $policy = $priv_user->EffectiveMFAPolicy;
    is( $policy->{Mode},  'Required', 'Privileged user gets Default Mode when no Privileged key' );
    is( $policy->{Drift}, 1,          'Privileged user gets Default Drift' );

    $policy = $unpriv_user->EffectiveMFAPolicy;
    is( $policy->{Mode},  'Required', 'Unprivileged user gets Default Mode when no Unprivileged key' );
    is( $policy->{Drift}, 1,          'Unprivileged user gets Default Drift' );

    RT->Config->Set( 'MFAPolicy', { Default => { Mode => 'Off', Drift => 0 } } );
}

diag 'Privileged MFAPolicy config key applied to privileged user';
{
    RT->Config->Set(
        'MFAPolicy',
        {   Default    => { Mode => 'Off',      Drift => 0 },
            Privileged => { Mode => 'Required', Drift => 1 },
        }
    );

    my $user = RT::Test->load_or_create_user(
        Name       => 'mfa_priv_user',
        Privileged => 1
    );

    my $policy = $user->EffectiveMFAPolicy;
    is( $policy->{Mode},  'Required', 'Privileged user gets Privileged Mode' );
    is( $policy->{Drift}, 1,          'Privileged user gets Privileged Drift' );

    RT->Config->Set( 'MFAPolicy', { Default => { Mode => 'Off', Drift => 0 } } );
}

diag 'Unprivileged MFAPolicy config key applied to unprivileged user';
{
    RT->Config->Set(
        'MFAPolicy',
        {   Default      => { Mode => 'Off',      Drift => 0 },
            Unprivileged => { Mode => 'Optional', Drift => 1 },
        }
    );

    my $user = RT::Test->load_or_create_user(
        Name       => 'mfa_unpriv_user',
        Privileged => 0
    );

    my $policy = $user->EffectiveMFAPolicy;
    is( $policy->{Mode},  'Optional', 'Unprivileged user gets Unprivileged Mode' );
    is( $policy->{Drift}, 1,          'Unprivileged user gets Unprivileged Drift' );

    RT->Config->Set( 'MFAPolicy', { Default => { Mode => 'Off', Drift => 0 } } );
}

diag 'Privileged user falls back to Default MFAPolicy when Privileged key absent';
{
    RT->Config->Set(
        'MFAPolicy',
        {   Default      => { Mode => 'Optional', Drift => 1 },
            Unprivileged => { Mode => 'Off',      Drift => 0 },
        }
    );

    my $user = RT::Test->load_or_create_user(
        Name       => 'mfa_priv_fallback',
        Privileged => 1
    );

    my $policy = $user->EffectiveMFAPolicy;
    is( $policy->{Mode},  'Optional', 'Privileged user falls back to Default Mode' );
    is( $policy->{Drift}, 1,          'Privileged user falls back to Default Drift' );

    RT->Config->Set( 'MFAPolicy', { Default => { Mode => 'Off', Drift => 0 } } );
}

diag 'Hardcoded MFAPolicy fallback when no matching key and no Default';
{
    RT->Config->Set( 'MFAPolicy', { Unprivileged => { Mode => 'Required', Drift => 1 }, } );

    my $user = RT::Test->load_or_create_user(
        Name       => 'mfa_no_default',
        Privileged => 1
    );

    my $policy = $user->EffectiveMFAPolicy;
    is( $policy->{Mode},  'Off', 'Falls back to hardcoded Mode Off' );
    is( $policy->{Drift}, 0,     'Falls back to hardcoded Drift 0' );

    RT->Config->Set( 'MFAPolicy', { Default => { Mode => 'Off', Drift => 0 } } );
}

diag 'Group MFA policy takes precedence over Privileged config';
{
    RT->Config->Set(
        'MFAPolicy',
        {   Default    => { Mode => 'Off',      Drift => 0 },
            Privileged => { Mode => 'Optional', Drift => 1 },
        }
    );

    my $mfa_group = RT::Test->load_or_create_group('MFAOverrideGroup');
    $mfa_group->SetMFAPolicy( Mode => 'Required', Drift => 0 );

    my $user = RT::Test->load_or_create_user(
        Name       => 'mfa_group_override',
        Privileged => 1
    );
    $mfa_group->AddMember( $user->PrincipalId );

    my $policy = $user->EffectiveMFAPolicy;
    is( $policy->{Mode},  'Required', 'Group policy Mode overrides Privileged config' );
    is( $policy->{Drift}, 0,          'Group policy Drift overrides Privileged config' );

    RT->Config->Set( 'MFAPolicy', { Default => { Mode => 'Off', Drift => 0 } } );
}

diag 'MFA attempt counter refuses attempts at the limit and resets after the window';
{
    my $user = RT::Test->load_or_create_user(
        Name     => 'mfa_lockout_api',
        Password => 'password',
    );

    my ( $reserved, $count );

    for my $n ( 1 .. $RT::MFA::TOTP::MAX_VERIFY_ATTEMPTS ) {
        ( $reserved, $count ) = $user->ReserveMFAAttempt;
        ok( $reserved, "Attempt $n reserved" );
        is( $count, $n, "Attempt $n counted" );
    }

    ( $reserved, $count ) = $user->ReserveMFAAttempt;
    ok( !$reserved, 'Attempt beyond MAX_VERIFY_ATTEMPTS is refused' );
    is( $count, $RT::MFA::TOTP::MAX_VERIFY_ATTEMPTS, 'Refused attempt reports the current count' );
    is( $user->FirstAttribute('MFAFailedAttempts')->Content->{Count},
        $RT::MFA::TOTP::MAX_VERIFY_ATTEMPTS, 'Refused attempt is not counted' );

    my ( $is_locked, $remaining ) = $user->IsMFALockedOut;
    ok( $is_locked, 'IsMFALockedOut returns locked' );
    cmp_ok( $remaining, '>', 0, 'Remaining seconds reported' );

    # Backdate the most-recent-attempt timestamp past the lockout window
    # to simulate the interval elapsing without sleeping in tests.
    my $backdate = sub {
        $user->SetAttribute(
            Name    => 'MFAFailedAttempts',
            Content => {
                Count => $RT::MFA::TOTP::MAX_VERIFY_ATTEMPTS,
                At    => time - $RT::MFA::TOTP::LOCKOUT_INTERVAL - 1
            },
        );
    };

    $backdate->();
    ( $reserved, $count ) = $user->ReserveMFAAttempt;
    ok( $reserved, 'Attempt reserved again after the lockout window' );
    is( $count, 1, 'Count restarts after the lockout window' );

    $backdate->();
    ( $is_locked, $remaining ) = $user->IsMFALockedOut;
    ok( !$is_locked, 'Lockout auto-clears after interval' );
    is( $remaining, 0, 'Remaining is 0' );

    ok( !$user->FirstAttribute('MFAFailedAttempts'), 'Attribute cleared as side effect' );
}

diag 'ClearTOTPEnrollment also clears failed-attempt state';
{
    my $user = RT::Test->load_or_create_user(
        Name     => 'mfa_clear_lockout',
        Password => 'password',
    );

    $user->ReserveMFAAttempt;
    ok( $user->FirstAttribute('MFAFailedAttempts'), 'Attempt recorded' );

    $user->ClearTOTPEnrollment;
    ok( !$user->FirstAttribute('MFAFailedAttempts'), 'ClearTOTPEnrollment clears failure state' );
}

diag 'ExpireStaleMFAPending discards timed-out or disabled pending logins';
{
    my $user = RT::Test->load_or_create_user(
        Name     => 'mfa_pending_expiry',
        Password => 'password',
    );
    my @keys = qw/MFAPendingUserID MFAPendingAt MFAPendingNext MFAPendingPasswordViolation MFAPendingTOTPSecret/;

    local %HTML::Mason::Commands::session;
    my $pending = sub {
        %HTML::Mason::Commands::session = (
            MFAPendingUserID            => $user->Id,
            MFAPendingAt                => shift,
            MFAPendingNext              => '/Ticket/Display.html?id=1',
            MFAPendingPasswordViolation => 1,
            MFAPendingTOTPSecret        => 'SECRET',
        );
    };

    $pending->(time);
    RT::Interface::Web::ExpireStaleMFAPending();
    is( $HTML::Mason::Commands::session{MFAPendingUserID}, $user->Id, 'Fresh pending login is kept' );

    $pending->( time - $RT::MFA::TOTP::PENDING_TIMEOUT - 1 );
    RT::Interface::Web::ExpireStaleMFAPending();
    ok( !( grep { exists $HTML::Mason::Commands::session{$_} } @keys ), 'Timed-out pending login is discarded' );

    $pending->(undef);
    RT::Interface::Web::ExpireStaleMFAPending();
    ok( !exists $HTML::Mason::Commands::session{MFAPendingUserID}, 'Pending login without a start time is discarded' );

    my ( $ok, $msg ) = $user->SetDisabled(1);
    ok( $ok, "Disabled user: $msg" );
    $pending->(time);
    RT::Interface::Web::ExpireStaleMFAPending();
    ok( !( grep { exists $HTML::Mason::Commands::session{$_} } @keys ), 'Pending login of a disabled user is discarded' );
}

diag 'rt-importer drops TOTP enrollment from imported users';
{
    require RT::Migrate::Importer;
    my $importer = RT::Migrate::Importer->new;
    $importer->LoadMetadata( { Format => '0.8', Organization => RT->Config->Get('Organization') } );

    my $existing = RT::Test->load_or_create_user(
        Name         => 'mfa_import_existing',
        EmailAddress => 'mfa_import_existing@example.com',
    );
    ok( !$existing->__Value('TOTPSecret'), 'Existing user has no TOTP secret' );

    my $data = {
        Principal    => 'RT::Principal-mfa_import_existing',
        Disabled     => 0,
        Name         => 'mfa_import_existing',
        EmailAddress => 'mfa_import_existing@example.com',
        TOTPSecret   => 'gcm:00:00:00',
        TOTPEnrolled => 1,
    };
    RT::User->PreInflate( $importer, 'RT::User-mfa_import_existing', $data );
    $existing->Load( $existing->Id );
    ok( !$existing->__Value('TOTPSecret'), 'Merged user does not get the source TOTP secret' );
    ok( !$existing->TOTPEnrolled,          'Merged user is not enrolled' );

    $data = {
        Principal    => 'RT::Principal-mfa_import_new',
        Disabled     => 0,
        Name         => 'mfa_import_new',
        EmailAddress => 'mfa_import_new@example.com',
        TOTPSecret   => 'gcm:00:00:00',
        TOTPEnrolled => 1,
    };
    RT::User->PreInflate( $importer, 'RT::User-mfa_import_new', $data );
    ok( !exists $data->{TOTPSecret},   'New user data has no TOTP secret' );
    ok( !exists $data->{TOTPEnrolled}, 'New user data is not enrolled' );
}

diag 'rt-rotate-secret-key re-encrypts TOTP secrets under the configured key';
{
    my $new_key = RT->Config->Get('SecretKey');
    my $old_key = 'old-secret-key';

    my $enrolled = RT::Users->new( RT->SystemUser );
    $enrolled->FindAllRows;
    $enrolled->Limit( FIELD => 'TOTPSecret', OPERATOR => 'STARTSWITH', VALUE => 'gcm:' );
    my $already = $enrolled->Count;

    my %secret = ( mfa_rotate_enabled => 'JBSWY3DPEHPK3PXA', mfa_rotate_disabled => 'JBSWY3DPEHPK3PXB' );
    my %user;
    RT->Config->Set( SecretKey => $old_key );
    for my $name ( sort keys %secret ) {
        $user{$name} = RT::Test->load_or_create_user( Name => $name );
        my ( $ok, $msg ) = $user{$name}->SetTOTPSecret( $secret{$name} );
        ok( $ok, "Enrolled $name under the old key: $msg" );
    }
    RT->Config->Set( SecretKey => $new_key );
    my ( $ok, $msg ) = $user{mfa_rotate_disabled}->SetDisabled(1);
    ok( $ok, "Disabled mfa_rotate_disabled: $msg" );

    my $corrupt = RT::Test->load_or_create_user( Name => 'mfa_rotate_corrupt' );
    ( $ok, $msg ) = $corrupt->_Set( Field => 'TOTPSecret', Value => 'gcm:00:00:00', RecordTransaction => 0 );
    ok( $ok, "Stored an undecryptable secret: $msg" );

    my %raw  = map { $_ => $user{$_}->__Value('TOTPSecret') } keys %user;
    my %txns = map { $_ => $user{$_}->Transactions->Count } keys %user;

    my ( $fh, $key_file ) = File::Temp::tempfile( DIR => RT::Test->temp_directory );
    print $fh "$old_key\n";
    close $fh;

    my $script = $RT::SbinPath . '/rt-rotate-secret-key';

    my ( $ret, $out ) = RT::Test->run_and_capture( command => $script, after_open => sub { close $_[0] } );
    is( $ret >> 8, 2, 'Exits 2 when no old key is entered' );
    like( $out, qr/^No old key entered$/m, 'Reports the missing key' );

    ( $ret, $out ) = RT::Test->run_and_capture(
        command    => $script,
        after_open => sub { print { $_[0] } "$old_key\n" },
    );
    is( $ret >> 8, 1, 'Dry run with the prompted key exits 1 when a secret cannot be decrypted' );
    like(
        $out,
        qr/^Would re-encrypt 2 TOTP secret\(s\); $already already used the new key; 1 could not be decrypted\.$/m,
        'Dry run uses the prompted key'
    );

    my ( $same_fh, $same_file ) = File::Temp::tempfile( DIR => RT::Test->temp_directory );
    print $same_fh $new_key;
    close $same_fh;
    ( $ret, $out ) = RT::Test->run_and_capture( command => $script, 'old-key-file' => $same_file );
    is( $ret >> 8, 2, 'Exits 2 when the old key matches the configured key' );
    like( $out, qr/^The old key matches the configured \$SecretKey\./m, 'Reports the unchanged key' );

    ( $ret, $out ) = RT::Test->run_and_capture( command => $script, 'old-key-file' => $key_file );
    is( $ret >> 8, 1, 'Dry run exits 1 when a secret cannot be decrypted' );
    like(
        $out,
        qr/^Would re-encrypt 2 TOTP secret\(s\); $already already used the new key; 1 could not be decrypted\.\n  #@{[ $corrupt->Id ]} mfa_rotate_corrupt\nDry run; rerun with --rotate to save changes\.$/m,
        'Dry run reports counts and the undecryptable user'
    );
    for my $name ( sort keys %user ) {
        my $reloaded = RT::User->new( RT->SystemUser );
        $reloaded->Load( $user{$name}->Id );
        is( $reloaded->__Value('TOTPSecret'), $raw{$name}, "Dry run leaves $name unchanged" );
    }

    ( $ret, $out ) = RT::Test->run_and_capture(
        command        => $script,
        'old-key-file' => $key_file,
        args           => '--rotate',
    );
    is( $ret >> 8, 1, '--rotate exits 1 when a secret cannot be decrypted' );
    like(
        $out,
        qr/^Re-encrypted 2 TOTP secret\(s\); $already already used the new key; 1 could not be decrypted\.$/m,
        '--rotate reports counts'
    );
    for my $name ( sort keys %user ) {
        my $reloaded = RT::User->new( RT->SystemUser );
        $reloaded->Load( $user{$name}->Id );
        isnt( $reloaded->__Value('TOTPSecret'), $raw{$name}, "$name has a new ciphertext" );
        is( $reloaded->TOTPSecretDecrypted, $secret{$name}, "$name decrypts to the same secret under the new key" );
        is( $reloaded->Transactions->Count, $txns{$name},   "No transaction recorded for $name" );
    }
    $corrupt->Load( $corrupt->Id );
    is( $corrupt->__Value('TOTPSecret'), 'gcm:00:00:00', 'Undecryptable secret is left untouched' );

    ( $ok, $msg ) = $corrupt->ClearTOTPEnrollment;
    ok( $ok, "Cleared the undecryptable enrollment: $msg" );

    ( $ret, $out ) = RT::Test->run_and_capture( command => $script, 'old-key-file' => $key_file );
    is( $ret >> 8, 0, 'Rerun exits 0' );
    like(
        $out,
        qr/^Would re-encrypt 0 TOTP secret\(s\); @{[ $already + 2 ]} already used the new key; 0 could not be decrypted\.$/m,
        'Rerun skips secrets already under the new key'
    );
}

done_testing;
