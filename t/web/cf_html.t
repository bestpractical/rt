use strict;
use warnings;

use RT::Test tests => undef;

my $content = join ' ', ('<h3>The quick brown fox jumps over the lazy dog.</h3>') x 5;
$content = join '<br>', $content, $content, $content;

my $escaped_content = $content;
RT::Interface::Web::EscapeHTML( \$escaped_content );

my $cf = RT::CustomField->new( RT->SystemUser );
$cf->Load('Content');
ok( $cf->Id, 'Found custom field' );

my $article = RT::Article->new( RT->SystemUser );
my ( $ret, $msg ) = $article->Create( Class => 'General', Name => 'Test html content' );
ok( $ret, 'Created article' );

my ( $base, $m ) = RT::Test->started_ok;

$m->login;

my $cf_input = RT::Interface::Web::GetCustomFieldInputName(
    Object      => $article,
    CustomField => $cf,
);

$m->get_ok( '/Articles/Article/Edit.html?id=' . $article->Id );

$m->submit_form_ok(
    {
        with_fields => {
            $cf_input => $content,
        },
        button => 'Submit',
    },
    'Set content'
);

$m->content_contains( "<li>Content $escaped_content added</li>", 'content found' );

my $new_content         = '<h3>The quick brown fox jumps over the lazy dog.</h3>';
my $escaped_new_content = $new_content;
RT::Interface::Web::EscapeHTML( \$escaped_new_content );

$m->submit_form_ok(
    {
        with_fields => {
            $cf_input => $new_content,

        },
        button => 'Submit',
    },
    'Update content'
);

$m->content_contains( "<li>Content $escaped_content changed to $escaped_new_content</li>", 'Content was updated' );

my $newer_content         = '<h3>The quick yellow fox jumps over the lazy dog.</h3>';
my $escaped_newer_content = $newer_content;
RT::Interface::Web::EscapeHTML( \$escaped_newer_content );

$m->submit_form_ok(
    {
        with_fields => {
            $cf_input => $newer_content,

        },
        button => 'Submit',
    },
    'Update content again'
);

$m->content_contains( "<li>Content $escaped_new_content changed to $escaped_newer_content</li>",
    'Content was updated' );

my $txn = $article->Transactions->Last;
$m->get_ok( '/Helpers/TextDiff?TransactionId=' . $txn->id );
$m->content_like( qr{<del>brown\s*</del><ins>yellow\s*</ins>}, 'text diff has the brown => yellow change' );

$m->back;
$m->follow_link_ok( { text => 'Display' } );
$m->content_contains( $newer_content, 'Content on display page' );

$m->back;
$m->submit_form_ok(
    {
        with_fields => {
            $cf_input => '',
        },
        button => 'Submit',
    },
    'Delete content'
);

$m->content_contains( "<li>$escaped_newer_content is no longer a value for custom field Content</li>",
    'Content was deleted' );

$m->follow_link_ok( { text => 'History' } );
$m->content_like(
    qr/Content\sdeleted.+\Q$newer_content\E.+
       Content\schanged.+From:.+\Q$new_content\E.+To:.+\Q$newer_content\E.+
       Content\schanged.+From:.+\Q$content\E.+To:.+\Q$new_content\E.+
       Content\sadded.+\Q$content\E/xs,
    'Content change details in newest-first order'
);

# The wiki formatter runs after the scrubber, so it can build links the scrubber never saw.
my $canary   = RT::Test->xss_marker;
my @payloads = (
    qq{[javascript:alert('$canary')|plain scheme]},
    qq{[JaVaScRiPt:alert('$canary')|mixed case scheme]},
    qq{[ javascript:alert('$canary')|leading space]},
    qq{[java\tscript:alert('$canary')|tab inside scheme]},
    qq{[data:text/html;base64,PHN2Zy9vbmxvYWQ9YWxlcnQoMSk+|data url]},
    qq{[vbscript:msgbox('$canary')|vbscript]},
    qq{[javascript:1" onmouseover="alert('$canary')|quote escapes the href]},
    qq{[http://example.com/"onpointerover=alert('$canary');"|quote in a http url]},
    qq{http://example.com/"onpointerover=alert('$canary');"},
);

my $good_link = 'http://example.com/good';
my $wikitext_content = join "\n\n", @payloads, "[$good_link|a good link]";

# Ticket custom fields are scrubbed restrictively, everything else permissively.
my %cf = (
    ticket  => make_cf( 'Wiki Ticket CF',  RT::Ticket->CustomFieldLookupType ),
    article => make_cf( 'Wiki Article CF', RT::Article->CustomFieldLookupType ),
);

my $queue = RT::Test->load_or_create_queue( Name => 'General' );
ok( $queue->id, 'loaded the General queue' );
ok( ( $cf{ticket}->AddToObject( RT::Queue->new( RT->SystemUser ) ) )[0],
    'applied the ticket custom field globally' );

my $class = RT::Class->new( RT->SystemUser );
ok( ( $class->Create( Name => 'Wikitext', Description => 'wikitext tests' ) )[0],
    'created an article class' );
ok( ( $cf{article}->AddToObject($class) )[0], 'applied the article custom field to the class' );

my $ticket = RT::Test->create_ticket(
    Queue                            => $queue->id,
    Subject                          => 'Wikitext custom field rendering',
    'CustomField-' . $cf{ticket}->id => $wikitext_content,
);
ok( $ticket->id, 'created a ticket with the payloads in a wikitext custom field' );
is( $ticket->FirstCustomFieldValue( $cf{ticket}->id ), $wikitext_content,
    'the ticket custom field stored the payloads verbatim' );

my $wikitext_article = RT::Article->new( RT->SystemUser );
ok( ( $wikitext_article->Create( Name => 'Wikitext', Summary => 'wikitext tests', Class => $class->id ) )[0],
    'created an article' );
ok( ( $wikitext_article->AddCustomFieldValue( Field => $cf{article}->id, Value => $wikitext_content ) )[0],
    'set the payloads in the article wikitext custom field' );

check_display( 'ticket', "/Ticket/Display.html?id=" . $ticket->id, $cf{ticket} );

# The permissive scrubber keeps event handlers and data: URLs on purpose, so the article
# skips the checks for those.
check_display( 'article', "/Articles/Article/Display.html?id=" . $wikitext_article->id,
    $cf{article}, Permissive => 1 );

sub make_cf {
    my ( $name, $lookup_type ) = @_;
    my $cf = RT::CustomField->new( RT->SystemUser );
    my ( $ok, $msg ) = $cf->Create(
        Name       => $name,
        Type       => 'Wikitext',
        MaxValues  => 1,
        LookupType => $lookup_type,
    );
    ok( $ok, "created the '$name' wikitext custom field: $msg" );
    return $cf;
}

sub check_display {
    my ( $note, $path, $cf, %args ) = @_;

    $m->get_ok( $base . $path, "fetched the $note display page" );

    my $value = $m->dom->at( '#CF-' . $cf->id . '-ShowRow .current-value' );
    ok( $value, "$note: found the rendered custom field value" )
        or return;

    ok( !$value->at('script'), "$note: no script element" );

    my @script_urls = grep { defined && /^javascript:/i }
        map { $_->attr('href') } $value->find('a')->each;
    is_deeply( \@script_urls, [], "$note: no link points at a javascript: URL" );

    for my $text ( 'plain scheme', 'quote escapes the href' ) {
        like( $value->all_text, qr/\Q$text\E/, "$note: the text of the '$text' link is still shown" );
    }

    ok( $value->at( qq{a[href="$good_link"]} ), "$note: a safe link is still rendered as a link" );

    return if $args{Permissive};

    # Browsers drop tabs, newlines, and leading control characters before parsing the scheme.
    my @executable;
    for my $node ( $value->find('[href], [src]')->each ) {
        for my $attr (qw/href src/) {
            my $url = $node->attr($attr);
            next unless defined $url;
            $url =~ s/[\x09\x0a\x0d]//g;
            $url =~ s/^[\x00-\x20]+//;
            push @executable, $url if $url =~ /^(?:javascript|data|vbscript):/i;
        }
    }
    is_deeply( \@executable, [], "$note: no link uses an executable URL scheme" );

    my @handlers;
    for my $node ( $value->find('*')->each ) {
        push @handlers, grep { /^on/i } sort keys %{ $node->attr };
    }
    is_deeply( \@handlers, [], "$note: no event handler attributes" );
}

done_testing;
