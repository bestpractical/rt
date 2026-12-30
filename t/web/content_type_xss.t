use strict;
use warnings;

use File::Basename;
use File::Temp;
use RT::Test::REST2 tests => undef;
use RT::Util 'CanonicalizeContentType';
use MIME::Base64;

my $HTML_FH = File::Temp->new(UNLINK => 0, SUFFIX => '.html');

print $HTML_FH <<EOHTML;
<html>
    <body>
        <h1>Test</h1>
    </body>
</html>
EOHTML

my $HTML_Name = "$HTML_FH";
my $HTML_ShortName = basename($HTML_Name);

$HTML_FH = undef;

END {
    unlink $HTML_Name;
}

diag 'CVE-2022-25802: uploaded HTML is not served as HTML';

foreach my $strictness (1, 0) {
    foreach my $trust_level (0, 1) {
        RT->Config->Set('StrictContentTypes', $strictness);
        RT->Config->Set('TrustHTMLAttachments', $trust_level);

        my ($url, $m) = RT::Test->started_ok;
        ok $m->login, 'logged in';

        my $cf = RT::Test->load_or_create_custom_field(
            Name  => 'cve-test',
            Queue => 0,
            Type  => 'Binary',
        );

        my $queue = RT::Test->load_or_create_queue( Name => 'General' );
        ok( $queue && $queue->id, "Loaded General queue" );

        diag("transaction HTML attachment with normal content type");
        {
            $m->goto_create_ticket( $queue );

            $m->form_name('TicketCreate');
            $m->field('Subject', 'Known Content-Type Handling');
            $m->field('Attach',  $HTML_Name);
            $m->field('Content', 'Some content');

            $m->click('SubmitTicket');
            is($m->status, 200, "request successful");

            $m->content_contains('Known Content-Type Handling', 'we have subject on the page');
            $m->content_contains('Some content', 'and content');
            $m->text_contains($HTML_ShortName, 'page has file name');

            $m->follow_link_ok( { url_regex => qr/$HTML_ShortName/ } );
            like( $m->response->header('Content-Type'),
                qr/;\s*charset=/,
                'Content-Type of text has charset',
            );
            is($m->content_type, ($trust_level ? "text/html" : 'text/plain'), 'Content-Type is expected type');
            is($m->response->header('X-Content-Type-Options'), ($strictness ? 'nosniff' : ()), 'Has X-Content-Type-Options header');
            is($m->content, RT::Test->file_content($HTML_Name), "Text content matches");

            my $ticket = RT::Test->last_ticket;

            $m->goto_ticket($ticket->id);
            $m->follow_link(id => 'page-jumbo');

            $m->form_name('TicketModifyAll');
            $m->field('Object-RT::Ticket-'.$ticket->id.'-CustomField-'.$cf->id.'-Upload', $HTML_Name);

            $m->submit;
            is($m->status, 200, "modification successful");

            $m->goto_ticket($ticket->id);

            $m->follow_link_ok( { url_regex => qr{Download/CustomFieldValue/\d+/\Q$HTML_ShortName\E} } );
            like( $m->response->header('Content-Type'),
                qr/;\s*charset=/,
                'Content-Type of text has charset',
            );
            is($m->content_type, ($trust_level ? "text/html" : 'text/plain'), 'Content-Type is expected type');
            is($m->response->header('X-Content-Type-Options'), ($strictness ? 'nosniff' : ()), 'Has X-Content-Type-Options header');
            is($m->content, RT::Test->file_content($HTML_Name), "Text content matches");
        }

        diag("transaction HTML attachment with bogus content type");
        {
            $m->goto_create_ticket( $queue );

            $m->form_name('TicketCreate');
            $m->field('Subject', 'Unknown Content-Type Handling');
            $m->field('Attach',  $HTML_Name);
            $m->current_form->find_input('Attach')->headers('Content-Type' => 'bogus');
            $m->field('Content', 'Some content');

            $m->click('SubmitTicket');
            is($m->status, 200, "request successful");

            $m->content_contains('Unknown Content-Type Handling', 'we have subject on the page');
            $m->content_contains('Some content', 'and content');
            $m->text_contains($HTML_ShortName, 'page has file name');

            $m->follow_link_ok( { url_regex => qr/$HTML_ShortName/ } );
            is($m->content_type, "text/plain", 'Content-Type of an unparseable type is text/plain');
            is($m->content, RT::Test->file_content($HTML_Name), "Text content matches");
            is($m->response->header('X-Content-Type-Options'), ($strictness ? 'nosniff' : ()), 'Has X-Content-Type-Options header');

            my $ticket = RT::Test->last_ticket;

            $m->goto_ticket($ticket->id);
            $m->follow_link(id => 'page-jumbo');

            $m->form_name('TicketModifyAll');
            $m->field('Object-RT::Ticket-'.$ticket->id.'-CustomField-'.$cf->id.'-Upload', $HTML_Name);
            $m->current_form->find_input('Object-RT::Ticket-'.$ticket->id.'-CustomField-'.$cf->id.'-Upload')->headers('Content-Type' => 'bogus');

            $m->submit;
            is($m->status, 200, "modification successful");

            $m->goto_ticket($ticket->id);

            $m->follow_link_ok( { url_regex => qr{Download/CustomFieldValue/\d+/\Q$HTML_ShortName\E} } );
            is($m->content_type, "text/plain", 'Content-Type of an unparseable type is text/plain');
            is($m->content, RT::Test->file_content($HTML_Name), "Text content matches");
            is($m->response->header('X-Content-Type-Options'), ($strictness ? 'nosniff' : ()), 'Has X-Content-Type-Options header');
        }

        $m->no_warnings_ok;
        $m = undef;

        RT::Test->stop_server;
    }
}

diag 'CanonicalizeContentType';

my @canonical = (
    [ undef,                               '' ],
    [ '',                                  '' ],
    [ 'image/svg+xml',                     'image/svg+xml' ],
    [ ' image/svg+xml',                    'image/svg+xml' ],
    [ "\timage/svg+xml ",                  'image/svg+xml' ],
    [ "\r\nimage/svg+xml",                 'image/svg+xml' ],
    [ 'IMAGE/SVG+XML',                     'image/svg+xml' ],
    [ ';image/svg+xml',                    'image/svg+xml' ],
    [ 'text/html; charset=UTF-8',          'text/html; charset=UTF-8' ],
    [ 'text/plain; x="a,b"',               'text/plain; x="a,b"' ],
    [ 'text/plain, text/html',             '' ],
    [ 'text/plain;charset=gbk, text/html', '' ],
    [ 'x/x, image/svg+xml',                '' ],
    [ 'image/svg+xml, text/plain',         '' ],
    [ 'text/plain image/svg+xml',          '' ],
    [ 'text/plain; charset',               '' ],
    [ 'text/plain; x="a,b", text/html',    '' ],
    [ "text/plain\ttext/html",             '' ],
    [ 'text /html',                        '' ],
    [ '*/*',                               '' ],
);

for my $case (@canonical) {
    my ( $input, $expected ) = @$case;
    my $label = defined $input ? "'$input'" : 'undef';
    $label =~ s/([^\x20-\x7e])/sprintf '\\x%02x', ord $1/ge;
    is( CanonicalizeContentType($input), $expected, "$label canonicalizes to '$expected'" );
}

RT->Config->Set( StrictContentTypes => 1 );
RT->Config->Set( TrustHTMLAttachments => undef );
my ( $baseurl, $web ) = RT::Test->started_ok;

my $mech = RT::Test::REST2->mech;
my $auth = RT::Test::REST2->authorization_header;
my $user = RT::Test::REST2->user;

my $general = RT::Queue->new( RT->SystemUser );
$general->Load('General');

$user->PrincipalObj->GrantRight( Right => $_, Object => $general )
    for qw(SeeQueue ShowTicket ModifyTicket SeeCustomField ModifyCustomField);

my $cf = RT::CustomField->new( RT->SystemUser );
my ( $cf_id, $msg ) = $cf->Create(
    LookupType => 'RT::Queue-RT::Ticket',
    Name       => 'Binary CF',
    Type       => 'Binary',
    MaxValues  => 0,
    Queue      => 'General',
);
ok( $cf_id, "created a Binary custom field: $msg" );

my $ticket = RT::Ticket->new( RT->SystemUser );
my ($ticket_id) = $ticket->Create( Queue => 'General', Subject => 'content type test' );
ok( $ticket_id, 'created a ticket' );

ok( $web->login( 'test', 'password' ), 'logged in to the web UI' );

my $svg = '<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>';

my @tests = (
    {   name     => 'svg with a leading space',
        type     => ' image/svg+xml',
        stored   => 'image/svg+xml',
        download => 1,
    },
    {   name     => 'svg mislabeled as pdf with a leading space',
        type     => ' application/pdf',
        stored   => 'application/pdf',
        download => 1,
    },
    {   name   => 'svg mislabeled as html with a leading space',
        type   => ' text/html',
        stored => 'text/html',
        served => 'text/plain',
    },
    {   name   => 'svg mislabeled as png',
        type   => 'image/png',
        stored => 'image/png',
        served => 'image/png',
    },
    {   name   => 'svg behind a comma',
        type   => 'text/plain, image/svg+xml',
        stored => '',
        served => 'text/plain',
    },
    {   name   => 'quoted comma in a parameter is not a second type',
        type   => 'text/plain; x="a,b"',
        stored => 'text/plain; x="a,b"',
        served => 'text/plain; x="a,b"',
    },
);

my $i = 0;
for my $test (@tests) {
    $i++;
    my $file = "payload$i.svg";
    diag $test->{name};

    my $res = $mech->put_json(
        "/REST/2.0/ticket/$ticket_id",
        {   CustomFields => {
                $cf_id => [
                    {   FileName    => $file,
                        FileType    => $test->{type},
                        FileContent => encode_base64($svg),
                    },
                ],
            },
        },
        'Authorization' => $auth,
    );
    is( $res->code, 200, 'added the custom field value' );

    my $values = $ticket->CustomFieldValues($cf_id);
    my $ocfv;
    while ( my $value = $values->Next ) {
        $ocfv = $value if $value->Content eq $file;
    }
    ok( $ocfv, "found the custom field value for $file" ) or next;

    is( $ocfv->ContentType // '', $test->{stored}, 'stored a canonical content type' );

    my @checks
        = $test->{download}
        ? ( [ 'Content-Disposition' => 'attachment' ] )
        : ( [ 'Content-Disposition' => undef ], [ 'Content-Type' => $test->{served} ] );

    $res = $mech->get( "/REST/2.0/download/cf/" . $ocfv->id, 'Authorization' => $auth );
    is( $res->code, 200, 'downloaded the value over REST 2.0' );
    check_headers( $res, \@checks, 'REST 2.0' );

    $web->get( "$baseurl/Download/CustomFieldValue/" . $ocfv->id . "/$file" );
    is( $web->status, 200, 'downloaded the value over the web UI' );
    check_headers( $web->response, \@checks, 'web UI' );
}

diag 'single value custom field on an asset, sent as a bare hash';

# A bare hash goes through a different branch of update_custom_fields than a list.
{
    my $catalog = RT::Catalog->new( RT->SystemUser );
    my ($catalog_id) = $catalog->Create( Name => 'Test catalog' );
    ok( $catalog_id, 'created a catalog' );

    $user->PrincipalObj->GrantRight( Right => $_, Object => $catalog )
        for qw(ShowCatalog ShowAsset ModifyAsset SeeCustomField ModifyCustomField);

    my $asset_cf = RT::CustomField->new( RT->SystemUser );
    my ($asset_cf_id) = $asset_cf->Create(
        LookupType => 'RT::Catalog-RT::Asset',
        Name       => 'Binary Asset CF',
        Type       => 'Binary',
        MaxValues  => 1,
    );
    ok( $asset_cf_id, 'created a single value Binary custom field' );
    $asset_cf->AddToObject($catalog);

    my $asset = RT::Asset->new( RT->SystemUser );
    my ($asset_id) = $asset->Create( Catalog => $catalog_id, Name => 'content type asset' );
    ok( $asset_id, 'created an asset' );

    my $file = 'asset.svg';
    my $res  = $mech->put_json(
        "/REST/2.0/asset/$asset_id",
        {   CustomFields => {
                $asset_cf_id => {
                    FileName    => $file,
                    FileType    => ' image/svg+xml',
                    FileContent => encode_base64($svg),
                },
            },
        },
        'Authorization' => $auth,
    );
    is( $res->code, 200, 'added the custom field value' );

    my $ocfv = $asset->CustomFieldValues($asset_cf_id)->First;
    ok( $ocfv, 'found the custom field value' );
    is( $ocfv->ContentType, 'image/svg+xml', 'stored a canonical content type' );

    $res = $mech->get( "/REST/2.0/download/cf/" . $ocfv->id, 'Authorization' => $auth );
    is( $res->code,                          200,          'downloaded the value over REST 2.0' );
    is( $res->header('Content-Disposition'), 'attachment', 'REST 2.0 Content-Disposition' );
    like( $res->decoded_content, qr/\Qalert(1)\E/, 'REST 2.0 still served the content' );

    $web->get( "$baseurl/Download/CustomFieldValue/" . $ocfv->id . "/$file" );
    is( $web->status,                                  200,          'downloaded the value over the web UI' );
    is( $web->response->header('Content-Disposition'), 'attachment', 'web UI Content-Disposition' );
    like( $web->content, qr/\Qalert(1)\E/, 'web UI still served the content' );
}

diag 'user image';

{
    $user->PrincipalObj->GrantRight( Right => 'ModifySelf' );

    my @tests = (
        { name => 'svg with a leading space', type => ' image/svg+xml',   stored => 'image/svg+xml' },
        { name => 'svg mislabeled as pdf',    type => ' application/pdf', stored => 'application/pdf' },
    );

    for my $test (@tests) {
        my $res = $mech->put_json(
            "/REST/2.0/user/" . $user->Id,
            {   Image            => encode_base64($svg),
                ImageContentType => $test->{type},
            },
            'Authorization' => $auth,
        );
        is( $res->code, 200, "updated the user with $test->{name}" );

        $user->Load( $user->Id );
        is( $user->ImageContentType, $test->{stored}, 'stored a canonical content type' );
        is( $user->Image,            $svg,            'stored the image' );

        $web->get( "$baseurl/Helpers/UserImage/" . $user->Id . "-" . $user->ImageSignature );
        is( $web->status,                                  200,          'downloaded the user image' );
        is( $web->response->header('Content-Disposition'), 'attachment', 'served as a download' );
    }
}

sub check_headers {
    my ( $response, $checks, $label ) = @_;
    for my $check (@$checks) {
        my ( $header, $expected ) = @$check;
        my $got = $response->header($header);
        $got =~ s/;\s*charset=.*// if defined $got && $header eq 'Content-Type';
        is( $got, $expected, "$label $header" );
    }
}

done_testing;
