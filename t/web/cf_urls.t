use strict;
use warnings;

use RT::Test tests => undef;

my ($base, $m) = RT::Test->started_ok;

my $link = RT::Test->load_or_create_custom_field(
    Name            => 'link',
    Type            => 'Freeform',
    MaxValues       => 1,
    Queue           => 0,
    LinkValueTo     => '__CustomField__',
);

my $include = RT::Test->load_or_create_custom_field(
    Name                    => 'include',
    Type                    => 'Freeform',
    MaxValues               => 1,
    Queue                   => 0,
    IncludeContentForValue  => '__CustomField__',
);

diag 'CVE-2011-2083: dangerous URLs in LinkValueTo and IncludeContentForValue are not linked';

my $data_uri = 'data:text/html;base64,PHNjcmlwdD5hbGVydChkb2N1bWVudC5jb29raWUpPC9zY3JpcHQ+';
my $xss      = q{')-eval(decodeURI('alert("xss")'))-('};

my $ticket = RT::Ticket->new(RT->SystemUser);
$ticket->Create(
    Queue                       => 'General',
    Subject                     => 'ticket A',
    'CustomField-'.$link->id    => $data_uri,
    'CustomField-'.$include->id => $xss,
);
ok $ticket->Id, 'created ticket';

ok $m->login('root', 'password'), "logged in";
$m->get_ok($base . "/Ticket/Display.html?id=" . $ticket->id);

# look for lack of link to data:text/html;base64,...
ok !$m->find_link(text => $data_uri), "no data: link";
ok !$m->find_link(url  => $data_uri), "no data: link";

# look for unescaped JS
$m->content_lacks($xss, 'escaped js');

$m->warning_like(qr/Potentially dangerous URL type/, "found warning about dangerous link");

my $id;
{
    my $ticket = RT::Ticket->new( RT->SystemUser );
    ($id) = $ticket->Create( Queue => 'General', Subject => 'custom field URLs' );
    ok( $id, 'created ticket' );
}

sub set_value {
    my $value = shift;

    my $ticket = RT::Ticket->new( RT->SystemUser );
    $ticket->Load($id);

    for my $cf ( $link, $include ) {
        my ( $ok, $msg ) = $ticket->AddCustomFieldValue( Field => $cf, Value => $value );
        ok( $ok, 'set value of custom field ' . $cf->Name ) or diag $msg;
    }
}

diag 'a safe URL is still linked';

set_value('https://example.com/safe');
$m->get_ok( $base . '/Ticket/Display.html?id=' . $id );
$m->no_warnings_ok;

my $value_link = $m->dom->at('a[href="https://example.com/safe"]');
ok( $value_link, 'LinkValueTo links the value' );

my $include_link = $m->dom->at('div.object_cf_value_include a');
ok( $include_link, 'IncludeContentForValue emits a link' );
is( $include_link->attr('href'), 'https://example.com/safe', 'IncludeContentForValue links the value' );

my %dangerous = (
    'tab in the scheme'          => "java\tscript:alert('xss')",
    'newline in the scheme'      => "java\nscript:alert('xss')",
    'carriage return in scheme'  => "java\rscript:alert('xss')",
    'leading control character'  => "\x01javascript:alert('xss')",
    'scheme from a placeholder'  => "__WebPath__javascript:alert('xss')",
    'plain javascript'           => "javascript:alert('xss')",
    'leading space, mixed case'  => " JaVaScRiPt:alert('xss')",
    'plain data'                 => "data:text/html,<script>alert('xss')</script>",
);

for my $name ( sort keys %dangerous ) {
    diag "dangerous URL is not linked: $name";

    set_value( $dangerous{$name} );
    $m->get_ok( $base . '/Ticket/Display.html?id=' . $id );

    ok( !$m->dom->at('a[href*="alert"]'), 'the value is not linked at all' );
    ok( !$m->dom->at('div.object_cf_value_include a'), 'no IncludeContentForValue link' );

    my @warnings = $m->get_warnings;
    is( scalar @warnings, 2, 'two warnings, one per custom field' );
    like( $_, qr/Potentially dangerous URL type/, 'warning about the dangerous URL' ) for @warnings;
}

done_testing;
