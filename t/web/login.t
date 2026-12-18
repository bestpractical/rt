use strict;
use warnings;

use RT::Test tests => undef;

my ( $baseurl, $m ) = RT::Test->started_ok;

my $ticket = RT::Test->create_ticket(
    Subject => 'ticket_foo',
    Queue   => 'General',
);

my ( $user, $pass ) = ( 'root', 'password' );

diag "normal login";
{
    $m->get($baseurl);
    $m->title_is('Login');
    is( $m->uri, $baseurl, "right url" );
    $m->content_lacks('autocomplete="off"');

    $m->submit_form(
        form_id => 'login',
        fields  => {
            user => $user,
            pass => 'wrong pass',
        }
    );
    $m->content_contains( "Your username or password is incorrect",
        'login error message' );
    $m->warning_like( qr/FAILED LOGIN for root/,
        "got failed login warning" );

    $m->submit_form(
        form_id => 'login',
        fields  => {
            user => $user,
            pass => $pass,
        }
    );

    $m->title_is( 'RT at a glance', 'logged in' );

    my $max_redirect = $m->max_redirect;
    $m->max_redirect(0);
    $m->follow_link_ok( { text => 'Logout' }, 'follow logout' );
    $m->title_is( 'Logout', 'logout' );
    $m->max_redirect($max_redirect);
}

diag "tangent login";

{
    $m->get( $baseurl . '/Ticket/Display.html?id=1' );
    $m->title_is('Login');
    $m->submit_form(
        form_id => 'login',
        fields  => {
            user => $user,
            pass => $pass,
        }
    );
    like( $m->uri, qr{/Ticket/Display\.html}, 'normal ticket page' );
    $m->follow_link_ok( { text => 'Logout' }, 'follow logout' );
}

diag "mobile login with not mobile client";
{
    $m->get( $baseurl . '/m' );
    is( $m->uri, $baseurl . '/m', "right url" );
    $m->content_contains( "/m/index.html?NotMobile=1", 'mobile login' );

    $m->submit_form(
        form_id => 'login',
        fields  => {
            user => $user,
            pass => 'wrong pass',
        }
    );
    $m->content_contains( "Your username or password is incorrect",
        'login error message' );
    $m->warning_like( qr/FAILED LOGIN for root/,
        "got failed login warning" );

    $m->submit_form(
        form_id => 'login',
        fields  => {
            user => $user,
            pass => $pass,
        }
    );
    like( $m->uri, qr{\Q$baseurl/m\E}, "mobile url" );
    $m->follow_link_ok( { text => 'Logout' }, 'follow logout' );
    $m->content_contains( "/m/index.html?NotMobile=1",
        'back to mobile login page' );
    $m->content_lacks( 'Logout', 'really logout' );
}

diag "mobile normal login, mobile off";
{

    # default browser in android 2.3.6
    $m->agent(
"Mozilla/5.0 (Linux; U; Android 2.3.6; en-us; Nexus One Build/GRK39F) AppleWebKit/533.1 (KHTML, like Gecko) Version/4.0 Mobile Safari/533.1"
    );

    $m->get($baseurl);
    is( $m->uri, $baseurl, "right url" );
    $m->content_lacks( "/m/index.html?NotMobile=1", 'normal UI login' );
}

RT::Test->stop_server;
RT->Config->Set(ShowMobileSite => 1);
( $baseurl, $m ) = RT::Test->started_ok;

diag "mobile normal login";
{

    # default browser in android 2.3.6
    $m->agent(
"Mozilla/5.0 (Linux; U; Android 2.3.6; en-us; Nexus One Build/GRK39F) AppleWebKit/533.1 (KHTML, like Gecko) Version/4.0 Mobile Safari/533.1"
    );

    $m->get($baseurl);
    is( $m->uri, $baseurl, "right url" );
    $m->content_contains( "/m/index.html?NotMobile=1", 'mobile login' );
    $m->submit_form(
        form_id => 'login',
        fields  => {
            user => $user,
            pass => $pass,
        }
    );
    is( $m->uri, $baseurl . '/m/', "mobile url" );
    $m->follow_link_ok( { text => 'Logout' }, 'follow logout' );
    $m->content_contains( "/m/index.html?NotMobile=1", 'back to mobile login page' );
    $m->content_lacks( 'Logout', 'really logout' );
}

diag "mobile tangent login";
{
    $m->get( $baseurl . '/Ticket/Display.html?id=1' );
    $m->content_contains( "/m/index.html?NotMobile=1", 'mobile login' );
    $m->submit_form(
        form_id => 'login',
        fields  => {
            user => $user,
            pass => $pass,
        }
    );
    like( $m->uri, qr{/m/ticket/show}, 'mobile ticket page' );
}

$m->no_warnings_ok;
RT::Test->stop_server;
RT->Config->Set( ShowMobileSite        => 0 );
RT->Config->Set( RestrictLoginReferrer => 1 );
RT->Config->Set( ReferrerWhitelist     => 'intranet.example.net:80', 'android-app://com.slack/' );
( $baseurl, $m ) = RT::Test->started_ok;

my $logged_in_marker = '<span class="current-user">root</span>';
my $refused_message  = 'Use RT&#39;s login page to log in';

my $referrer_ticket = RT::Test->create_ticket(
    Queue   => 'General',
    Subject => 'login referrer test',
);

# Each case uses a fresh browser so an earlier session can't mask a later one.

diag "Off-site Referer on /NoAuth/Login.html";
{
    my $m = RT::Test::Web->new;
    $m->add_header( Referer => 'http://evil.example.net/' );
    $m->get_ok("$baseurl/NoAuth/Login.html?user=root&pass=password");
    $m->content_contains( $refused_message, 'login was refused' );
    $m->content_lacks( $logged_in_marker,
        'off-site login request response is not authenticated' );
    $m->warning_like( qr/REJECTED LOGIN for root/, 'logged the rejection' );

    $m->delete_header('Referer');
    $m->get_ok($baseurl);
    $m->content_lacks( $logged_in_marker,
        'off-site login request created no authenticated session' );
    $m->title_is( 'Login', 'still at the login page' );
}

diag "No Referer on /NoAuth/Login.html";
{
    my $m = RT::Test::Web->new;
    $m->add_header( Referer => undef );
    $m->get_ok("$baseurl/NoAuth/Login.html?user=root&pass=password");
    $m->content_contains( $refused_message, 'login was refused' );
    $m->content_lacks( $logged_in_marker,
        'refererless login request response is not authenticated' );
    $m->warning_like( qr/REJECTED LOGIN for root/, 'logged the rejection' );

    $m->get_ok($baseurl);
    $m->content_lacks( $logged_in_marker,
        'refererless login request created no authenticated session' );
    $m->title_is( 'Login', 'still at the login page' );
}

diag "Off-site Referer with user and pass on a generic page";
{
    my $m = RT::Test::Web->new;
    $m->add_header( Referer => 'http://evil.example.net/' );
    $m->get_ok("$baseurl/index.html?user=root&pass=password");
    $m->content_contains( $refused_message, 'login was refused' );
    $m->content_lacks( $logged_in_marker,
        'off-site login request response is not authenticated' );
    $m->warning_like( qr/REJECTED LOGIN for root/, 'logged the rejection' );

    $m->delete_header('Referer');
    $m->get_ok($baseurl);
    $m->content_lacks( $logged_in_marker,
        'off-site login request created no authenticated session' );
    $m->title_is( 'Login', 'still at the login page' );
}

diag "Off-site Referer with user and pass on a page with side effects";
{
    my $m = RT::Test::Web->new;
    $m->add_header( Referer => 'http://evil.example.net/' );
    $m->get_ok("$baseurl/Ticket/Display.html?id=@{[$referrer_ticket->id]}&Action=Take&user=root&pass=password");
    $m->title_is( 'Login', 'off-site request is sent to the login page' );
    $m->content_contains( $refused_message, 'login was refused' );
    $m->content_contains( 'which may <strong>update a ticket',
        'login page warns that the original destination has side effects' );
    $m->content_lacks( $logged_in_marker,
        'off-site login request response is not authenticated' );
    $m->warning_like( qr/REJECTED LOGIN for root/, 'logged the rejection' );

    $m->delete_header('Referer');
    $m->get_ok($baseurl);
    $m->content_lacks( $logged_in_marker,
        'off-site login request created no authenticated session' );

    $referrer_ticket->Load( $referrer_ticket->id );
    is( $referrer_ticket->Owner, RT->Nobody->id,
        'off-site login request took no action on the ticket' );
}

# REST clients send no Referer, and IsPossibleCSRF confines a REST-created session to REST
# endpoints, so REST is exempt.

diag "REST 1.0 credentials are still accepted";
{
    my $m = RT::Test::Web->new;
    $m->add_header( Referer => undef );
    $m->get_ok("$baseurl/REST/1.0/show?id=ticket/@{[$referrer_ticket->id]}&user=root&pass=password");
    $m->content_contains( 'Subject: login referrer test',
        'REST 1.0 request authenticated and returned the ticket' );
}

diag "Referer of an RT page that is not the login page";
{
    my $m = RT::Test::Web->new;
    $m->add_header( Referer => "$baseurl/Ticket/Display.html?id=@{[$referrer_ticket->id]}" );
    $m->get_ok("$baseurl/NoAuth/Login.html?user=root&pass=password");
    $m->content_contains( $refused_message, 'login was refused' );
    $m->warning_like( qr/REJECTED LOGIN for root/, 'logged the rejection' );

    $m->delete_header('Referer');
    $m->get_ok($baseurl);
    $m->content_lacks( $logged_in_marker,
        'login from a non-login page created no authenticated session' );
}

diag "Referer on RT's host at another port";
{
    my $uri  = URI->new($baseurl);
    my $port = $uri->port + 1;

    my $m = RT::Test::Web->new;
    $m->add_header( Referer => 'http://' . $uri->host . ":$port/index.html" );
    $m->get_ok("$baseurl/index.html?user=root&pass=password");
    $m->content_contains( $refused_message, 'login was refused' );
    $m->warning_like( qr/REJECTED LOGIN for root/, 'logged the rejection' );

    $m->delete_header('Referer');
    $m->get_ok($baseurl);
    $m->content_lacks( $logged_in_marker, 'login from another port created no authenticated session' );
}

diag "Referer on a ReferrerWhitelist host";
{
    my $m = RT::Test::Web->new;
    $m->add_header( Referer => 'http://intranet.example.net/index.html' );
    $m->get_ok("$baseurl/index.html?user=root&pass=password");

    $m->delete_header('Referer');
    $m->get_ok("$baseurl/index.html");
    $m->content_contains( $logged_in_marker, 'login from a whitelisted host was accepted' );
}

diag "Referer on a ReferrerWhitelist host that is not a login page";
{
    my $m = RT::Test::Web->new;
    $m->add_header( Referer => 'http://intranet.example.net/Ticket/Display.html?id=1' );
    $m->get_ok("$baseurl/index.html?user=root&pass=password");
    $m->content_contains( $refused_message, 'login was refused' );
    $m->warning_like( qr/REJECTED LOGIN for root/, 'logged the rejection' );

    $m->delete_header('Referer');
    $m->get_ok($baseurl);
    $m->content_lacks( $logged_in_marker, 'login from a whitelisted non-login page created no authenticated session' );
}

diag "Referer on a ReferrerWhitelist app scheme";
{
    my $m = RT::Test::Web->new;
    $m->add_header( Referer => 'android-app://com.slack/' );
    $m->get_ok("$baseurl/index.html?user=root&pass=password");
    $m->content_contains( $refused_message, 'login was refused' );
    $m->warning_like( qr/REJECTED LOGIN for root/, 'logged the rejection' );

    $m->delete_header('Referer');
    $m->get_ok($baseurl);
    $m->content_lacks( $logged_in_marker, 'login from a whitelisted app scheme created no authenticated session' );
}

diag "Same-site login form still works";
{
    my $m = RT::Test::Web->new;
    $m->get_ok($baseurl);
    $m->title_is( 'Login', 'got the login page' );

    $m->add_header( Referer => $m->uri->as_string );
    $m->submit_form_ok(
        {   form_name => 'login',
            fields    => { user => 'root', pass => 'password' },
        },
        'submitted the login form'
    );
    $m->content_contains( $logged_in_marker, 'same-site form login authenticated' );

    $m->delete_header('Referer');
    $m->get_ok($baseurl);
    $m->content_contains( $logged_in_marker, 'session persists after login' );
}

done_testing;
