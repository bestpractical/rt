use strict;
use warnings;

use RT::Test nodb => 1, tests => undef;
use Test::Warn;
use CGI::PSGI;
use RT::Interface::Web; # This gets us HTML::Mason::Commands

{
    my $cf = 2;
    my %args = (
        'GroupingName' => {
            'Value'       => "bar",
            'Value-Magic' => 1
        },
    );

    my ($ret, $grouping) = HTML::Mason::Commands::_ValidateConsistentCustomFieldValues($cf, \%args);

    ok ( $ret, 'No duplicates found');
    is ( $grouping, 'GroupingName', 'Grouping is GroupingName');
}

{
    my $cf = 2;
    my %args = (
        'GroupingName'    => {
            'Value'       => "foo",
            'Value-Magic' => 1
        },
        'AnotherGrouping' => {
            'Value'       => "bar",
            'Value-Magic' => 1
        },
    );

    my ($ret, $grouping);
    warning_like {
        ($ret, $grouping) = HTML::Mason::Commands::_ValidateConsistentCustomFieldValues($cf, \%args);
    } qr/^CF 2 submitted with multiple differing values/i;

    ok ( !$ret, 'Caught duplicate values');
    is ( $grouping, 'AnotherGrouping', 'Defaulted to AnotherGrouping');
}

{
    local $HTML::Mason::Commands::r = bless {}, 'R';
    local $HTML::Mason::Commands::m = bless { cgi_object => CGI::PSGI->new( {} ) }, 'M';

    RT->Config->Set( WebDomain  => 'rt.example.com' );
    RT->Config->Set( WebPort    => 80 );
    RT->Config->Set( WebPath    => '/rt' );
    RT->Config->Set( WebBaseURL => 'http://rt.example.com' );
    RT->Config->Set( WebURL     => 'http://rt.example.com/rt/' );

    diag "Referer under RT's WebPath";
    ok( is_login_page('http://rt.example.com/rt/'), 'the index page' );
    ok( is_login_page('http://rt.example.com/rt/index.html'), 'the index page by name' );
    ok( is_login_page('http://rt.example.com/rt/NoAuth/Login.html'), 'the login page' );

    diag "Referer outside RT's WebPath";
    ok( !is_login_page('http://rt.example.com/'), 'the host root' );
    ok( !is_login_page('http://rt.example.com'), 'the host with no path' );
    ok( !is_login_page('http://rt.example.com/index.html'), 'an index page above RT' );
    ok( !is_login_page('http://rt.example.com/rtfm/index.html'), 'a path that only shares a prefix' );

    diag "Referer with RT at the root";
    RT->Config->Set( WebPath => '' );
    RT->Config->Set( WebURL  => 'http://rt.example.com/' );
    ok( is_login_page('http://rt.example.com/'), 'the host root is the index page' );
    ok( is_login_page('http://rt.example.com'), 'the host with no path is the index page' );
    ok( !is_login_page('http://rt.example.com/otherapp/index.html'), 'another application is not' );
}

sub is_login_page {
    my $referer = shift;
    %{ $HTML::Mason::Commands::m->cgi_object->env } = (
        HTTP_REFERER => $referer,
        HTTP_HOST    => 'rt.example.com',
        SERVER_PORT  => 80,
    );
    return RT::Interface::Web::IsLoginPageReferer();
}

done_testing;

package R;
sub path_info { '/index.html' }

package M;
sub cgi_object { $_[0]{'cgi_object'} }
