use strict;
use warnings;

use RT::Test tests => undef, config => 'Set( $DevelMode, 0 );';

use RT::AuthToken;

# The plack test server is forked from this process and inherits this wrapper, so
# creating the tripwire file makes draws fail inside the server too.
my $tripwire = File::Spec->catfile( RT::Test->temp_directory, 'csprng-fails' );
{
    no warnings 'redefine';
    my $real_urandom = \&Crypt::URandom::urandom;
    *Crypt::URandom::urandom = sub {
        die "Failed to read from /dev/urandom: simulated\n" if -e $tripwire;
        return $real_urandom->(@_);
    };
}

my ( $baseurl, $m ) = RT::Test->started_ok;

diag 'RT::Util::random_bytes';

my $bytes = RT::Util::random_bytes(16);
is( length $bytes, 16, 'random_bytes(16) returns 16 octets' );
ok( $bytes !~ /[^\x00-\xff]/, 'random_bytes returns octets, not wide characters' );

my %seen_bytes;
$seen_bytes{ RT::Util::random_bytes(16) }++ for 1 .. 100;
is( scalar keys %seen_bytes, 100, '100 calls to random_bytes(16) return 100 distinct values' );

# Crypt::URandom before 0.55 overflows a heap buffer on a negative length (CVE-2026-2474).
{
    my @logged;
    local $SIG{__WARN__} = sub { push @logged, @_ };
    for my $bad ( -1, 0, '', 'sixteen', '1e3', 3.5, undef ) {
        my $shown = defined $bad ? "'$bad'" : 'undef';
        is( RT::Util::random_bytes($bad), undef, "random_bytes($shown) returns undef" );
        is( RT::Util::random_hex($bad),   undef, "random_hex($shown) returns undef" );
    }
    is( scalar( grep { m{requires a positive integer count} } @logged ), 14, 'each bad count was logged' );
}

diag 'RT::Util::random_hex';

my $hex = RT::Util::random_hex(32);
is( length $hex, 32, 'random_hex(32) returns 32 characters' );
like( $hex, qr/^[0-9a-f]{32}\z/, 'random_hex returns lowercase hex digits only' );

is( length RT::Util::random_hex(16), 16, 'random_hex(16) returns 16 characters' );
is( length RT::Util::random_hex(15), 15, 'random_hex handles an odd length' );

my %seen_hex;
$seen_hex{ RT::Util::random_hex(32) }++ for 1 .. 100;
is( scalar keys %seen_hex, 100, '100 calls to random_hex(32) return 100 distinct values' );

sub hex_calls_during {
    my $code = shift;
    my @lengths;
    my $n = 0;
    no warnings 'redefine';
    local *RT::Util::random_hex = sub { push @lengths, $_[0]; sprintf '%0*d', $_[0], ++$n };
    $code->();
    return @lengths;
}

diag 'REST2 auth tokens';

my $token;
my @lengths = hex_calls_during( sub { $token = RT::AuthToken->_GenerateToken } );
is_deeply( \@lengths, [32], '_GenerateToken draws 32 hex digits from RT::Util' );
is( $token, '00000000000000000000000000000001',
    '_GenerateToken returns the CSPRNG value unaltered' );

like( RT::AuthToken->_GenerateToken, qr/^[0-9a-f]{32}\z/,
      '_GenerateToken returns 32 hex digits' );

diag 'User auth tokens behind RSS, iCal and CSRF MACs';

my $user = RT::Test->load_or_create_user( Name => 'randomness-test-user' );
ok( $user->id, 'created a test user' );

@lengths = hex_calls_during( sub { $user->GenerateAuthToken } );
is_deeply( \@lengths, [16], 'GenerateAuthToken draws 16 hex digits from RT::Util' );

$user->SetAuthToken(undef);
@lengths = hex_calls_during( sub { $user->GenerateAuthString('protect me') } );
is_deeply( \@lengths, [16],
           'GenerateAuthString mints its token from RT::Util when none is set' );

$user->GenerateAuthToken;
like( $user->_Value('AuthToken'), qr/^[0-9a-f]{16}\z/,
      'GenerateAuthToken stores 16 hex digits' );

my %seen_tokens;
for ( 1 .. 50 ) {
    $user->GenerateAuthToken;
    $seen_tokens{ $user->_Value('AuthToken') }++;
}
is( scalar keys %seen_tokens, 50, '50 generated auth tokens are all distinct' );

diag 'CSRF request tokens';

# StoreRequestToken needs a session user and a request path. The user already has an
# auth token, so the only draw is the request token itself.
{
    local $HTML::Mason::Commands::session{CurrentUser}
        = RT::CurrentUser->new( $user->id );
    local $HTML::Mason::Commands::r = MockRequest->new;

    my $request_token;
    @lengths = hex_calls_during(
        sub { $request_token = RT::Interface::Web::StoreRequestToken( {} ) } );
    is_deeply( \@lengths, [32], 'StoreRequestToken draws 32 hex digits from RT::Util' );
    is( $request_token, '00000000000000000000000000000001',
        'StoreRequestToken returns the CSPRNG value unaltered' );

    my $real = RT::Interface::Web::StoreRequestToken( {} );
    like( $real, qr/^[0-9a-f]{32}\z/, 'StoreRequestToken returns 32 hex digits' );
    ok( $HTML::Mason::Commands::session{CSRF}{$real},
        'the token keys the stored CSRF data' );
}

sub bytes_calls_during {
    my $code = shift;
    my @lengths;
    no warnings 'redefine';
    local *RT::Util::random_bytes = sub { push @lengths, $_[0]; "\0" x $_[0] };
    $code->();
    return @lengths;
}

diag 'Password salts';

@lengths = bytes_calls_during(
    sub { $user->_GeneratePassword_bcrypt('a password') } );
is_deeply( \@lengths, [16], 'the bcrypt salt is 16 octets from RT::Util' );

srand 12345;
my $bcrypt_first = $user->_GeneratePassword_bcrypt('a password');
srand 12345;
my $bcrypt_second = $user->_GeneratePassword_bcrypt('a password');
isnt( $bcrypt_first, $bcrypt_second,
      'the bcrypt salt does not depend on the state of rand()' );

@lengths = bytes_calls_during(
    sub { $user->_GeneratePassword_sha512('a password') } );
is_deeply( \@lengths, [16], 'the sha512 salt draws 16 octets from RT::Util' );

my ($sha_salt) = ( $user->_GeneratePassword_sha512('a password') =~ /^!sha512!([^!]+)!/ );
is( length $sha_salt, 16, 'the sha512 salt is 16 characters' );
like( $sha_salt, qr{^[a-zA-Z0-9+/]{16}\z}, 'the sha512 salt uses the base64 alphabet' );

srand 12345;
my $sha_first = $user->_GeneratePassword_sha512('a password');
srand 12345;
my $sha_second = $user->_GeneratePassword_sha512('a password');
isnt( $sha_first, $sha_second,
      'the sha512 salt does not depend on the state of rand()' );

diag 'Converting a Crypt::URandom failure into undef';

{
    no warnings 'redefine';
    local *Crypt::URandom::urandom = sub { die "Failed to read from /dev/urandom: simulated\n" };
    my @logged;
    local $SIG{__WARN__} = sub { push @logged, @_ };

    is( RT::Util::random_bytes(16), undef, 'random_bytes returns undef when the CSPRNG croaks' );
    is( RT::Util::random_hex(32),   undef, 'random_hex returns undef when the CSPRNG croaks' );

    is( scalar @logged, 2, 'each failure was logged once' );
    is( scalar( grep { m{Could not read \d+ octets from the system CSPRNG} } @logged ), 2,
        'the log says the CSPRNG could not be read' );
    is( scalar( grep { m{/dev/urandom} } @logged ), 2,
        'and carries the reason from Crypt::URandom' );
}

{
    no warnings 'redefine';
    local *Crypt::URandom::urandom = sub { return 'too short' };
    my @logged;
    local $SIG{__WARN__} = sub { push @logged, @_ };

    is( RT::Util::random_bytes(16), undef, 'a short read returns undef' );
    is( scalar( grep { m{Asked the system CSPRNG for 16 octets and got 9} } @logged ), 1,
        'the short read is logged with both lengths' );
}

diag 'Degrading when the CSPRNG is unavailable';

my @degraded;
sub with_dead_csprng {
    my $code = shift;
    no warnings 'redefine';
    local *RT::Util::random_bytes = sub { return };
    local *RT::Util::random_hex   = sub { return };
    local $SIG{__WARN__} = sub { push @degraded, @_ };
    return $code->();
}

sub authtoken_count {
    my $tokens = RT::AuthTokens->new( RT->SystemUser );
    $tokens->UnLimit;
    return $tokens->Count;
}

my $root = RT::CurrentUser->new( RT->SystemUser );
$root->Load('root');

diag 'Requested operations report the failure';

my $tokens_before = authtoken_count();
my ( $ok, $msg ) = with_dead_csprng( sub {
    RT::AuthToken->new($root)->Create( Owner => $root->Id, Description => 'should not exist' );
} );
ok( !$ok, 'creating a REST2 auth token fails' );
is( $msg, 'Could not generate a secure token', 'the caller is told why' );
is( authtoken_count(), $tokens_before, 'no auth token row was written' );

my $token_before = $user->_Value('AuthToken');
( $ok, $msg ) = with_dead_csprng( sub { $user->GenerateAuthToken } );
ok( !$ok, 'resetting the user auth token fails' );
is( $msg, 'Could not generate a secure token', 'the caller is told why' );
is( $user->_Value('AuthToken'), $token_before, 'the stored auth token is unchanged' );

ok( $user->SetPassword('a known password'), 'set a known password' );
my $password_before = $user->__Value('Password');
( $ok, $msg ) = with_dead_csprng( sub { $user->SetPassword('a new password') } );
ok( !$ok, 'setting a password fails rather than using a predictable salt' );
is( $msg, 'Could not set password', 'the caller is told why' );
is( $user->__Value('Password'), $password_before, 'the stored password hash is unchanged' );
ok( $user->IsPassword('a known password'), 'the old password still works' );

my $new_user = RT::User->new( RT->SystemUser );
( $ok, $msg ) = with_dead_csprng( sub {
    $new_user->Create(
        Name         => 'csprng-failure-user',
        EmailAddress => 'csprng-failure-user@example.com',
        Password     => 'a password',
    );
} );
ok( !$ok, 'creating a user with a password fails' );
is( $msg, 'Could not set password', 'the caller is told why' );

my $absent = RT::User->new( RT->SystemUser );
$absent->Load('csprng-failure-user');
ok( !$absent->id, 'and no half-built user was left behind' );

diag 'Incidental operations lose the feature, not the page';

my $legacy = RT::User->new( RT->SystemUser );
$legacy->Load( $user->id );
ok( $legacy->_Set( Field => 'Password',
                   Value => $legacy->_GeneratePassword_sha512('a legacy password') ),
    'stored a password in the legacy sha512 form' );
my $legacy_hash = $legacy->__Value('Password');
ok( with_dead_csprng( sub { $legacy->IsPassword('a legacy password') } ),
    'a valid legacy password still authenticates' );
is( $legacy->__Value('Password'), $legacy_hash,
    'the password was left in its old form rather than half-rehashed' );

my $legacy_token = 'a token stored at a lower cost';
my $auth_token   = RT::AuthToken->new($root);
my ($auth_token_id) = $auth_token->Create( Owner => $root->Id,
                                           Description => 'legacy cost token' );
ok( $auth_token_id, 'created an auth token' );
ok( $auth_token->_Set(
        Field => 'Token',
        Value => RT::User->_GeneratePassword_bcrypt(
            $legacy_token, 6, Crypt::Eksblowfish::Bcrypt::en_base64( 'a' x 16 ) ),
    ),
    'stored its hash at a lower bcrypt cost' );
my $legacy_token_hash = $auth_token->__Value('Token');
ok( with_dead_csprng( sub { $auth_token->IsToken($legacy_token) } ),
    'a valid auth token at a lower cost still validates' );
is( $auth_token->__Value('Token'), $legacy_token_hash,
    'the token was left in its old form rather than blanked' );
ok( $auth_token->IsToken($legacy_token), 'so it still validates afterwards' );
ok( $auth_token->Delete, 'removed the token this section created' );

$user->SetAuthToken(undef);
is( with_dead_csprng( sub { $user->GenerateAuthString('protect me') } ), undef,
    'GenerateAuthString returns undef instead of an unsigned string' );

{
    local $HTML::Mason::Commands::session{CurrentUser} = RT::CurrentUser->new( $user->id );
    local $HTML::Mason::Commands::session{CSRF}        = {};
    local $HTML::Mason::Commands::r                    = MockRequest->new;

    is( with_dead_csprng( sub { RT::Interface::Web::StoreRequestToken( {} ) } ), undef,
        'StoreRequestToken returns undef instead of a guessable token' );
    is_deeply( $HTML::Mason::Commands::session{CSRF}, {}, 'no CSRF entry was stored' );
}

# RT::Util is mocked out above, so only the call sites log here.
ok( scalar @degraded, 'no degradation above was silent' );
my @unnamed = grep { !m{Couldn't (?:generate an auth token|generate a bcrypt salt|hash a password|generate a request token)} } @degraded;
is_deeply( \@unnamed, [], 'every logged failure names the operation that gave up' );

diag 'The web interface stays usable';

SKIP: {
    skip 'the tripwire only reaches a test server forked from this process', 19
        unless $ENV{RT_TEST_WEB_HANDLER} =~ /plack|inline/;

    ok( $m->login( 'root', 'password' ), 'logged in' );

    # Without an auth token, building the feed links has to mint one.
    my $root_user = RT::User->new( RT->SystemUser );
    $root_user->Load('root');
    $root_user->SetAuthToken(undef);

    open my $trip, '>', $tripwire or die "Cannot create $tripwire: $!";
    close $trip;

    $m->get_ok( $baseurl . '/Search/Results.html?Query=' . 'Queue%3D%27General%27',
                'search results still load' );
    $m->content_lacks( 'An internal RT error has occurred',
                       'the page rendered rather than erroring' );
    $m->content_lacks( '/NoAuth/rss/', 'the RSS link is omitted rather than broken' );
    $m->content_lacks( '/NoAuth/iCal/', 'the iCal link is omitted rather than broken' );

    $m->get_ok( $baseurl . '/Prefs/AuthTokens.html', 'the auth token page loads' );
    $m->form_id('createAuthToken');
    $m->set_fields( Password => 'password', Description => 'token that cannot be minted' );
    $m->click('Create');
    is( $m->status, 200, 'the auth token page still renders' );
    $m->content_lacks( 'An internal RT error has occurred',
                       'no internal error page' );
    $m->content_contains( 'Unable to create a new authentication token',
                          'the user is told the token could not be created' );

    # The CSRF interstitial needs a token of its own, so this is the one web path that
    # refuses instead of degrading.
    $m->add_header( Referer => undef );
    $m->get( $baseurl . '/Search/Build.html?foo=bar' );
    is( $m->status, 500, 'a request needing the CSRF interstitial is refused' );
    $m->content_contains( 'Your request could not be verified',
                          'the user is told the request could not be verified' );
    $m->content_lacks( 'Possible cross-site request forgery',
                       'the interstitial is not offered without a token behind it' );
    $m->add_header( Referer => $baseurl );

    unlink $tripwire or die "Cannot remove $tripwire: $!";

    $m->add_header( Referer => undef );
    $m->get_ok( $baseurl . '/Search/Build.html?foo=bar',
                'the same request is served again afterwards' );
    $m->content_contains( 'Possible cross-site request forgery',
                          'and this time it gets the interstitial to confirm' );
    $m->add_header( Referer => $baseurl );

    is( authtoken_count(), $tokens_before, 'still no auth token was created' );

    # Not a count, which shifts as call sites change. /Elements/Error logs the text of
    # every Abort, so the interstitial wording shows up too.
    my @warnings = $m->get_warnings;
    ok( scalar @warnings, 'the administrator gets the cause in the log' );
    ok( scalar( grep { m{Couldn't generate a request token} } @warnings ),
        'including the request token the interstitial could not mint' );
    my @unexplained = grep {
        !m{/dev/urandom|authentication token|request could not be verified|Couldn't (?:generate|hash|sign)}
    } @warnings;
    is_deeply( \@unexplained, [], 'every logged error points at the entropy failure' );
}

done_testing;

package MockRequest;
sub new { return bless {}, shift }
sub path_info { return '/Ticket/Display.html' }
