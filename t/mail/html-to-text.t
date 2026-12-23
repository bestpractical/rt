use strict;
use warnings;

use RT::Test nodb => 1, tests => undef;

my $html = <<'EOF';
<html>
  <head>
    <title>Test HTML</title>
  </head>
  <body>
  <p>This is a top-level paragraph.</p>
  <blockquote>
    <p>This is a first-level quoted paragraph</p>
    <blockquote>
      <p>This is a second-level quoted paragraph</p>
      <p>So is this</p>
    </blockquote>
    <p>Back to first-level</p>
  </blockquote>
  <p>Back to top-level</p>
  </body>
</html>
EOF

my $expected = <<'EOF';
This is a top-level paragraph.

> This is a first-level quoted paragraph

>> This is a second-level quoted paragraph

>> So is this

> Back to first-level

Back to top-level
EOF

my $expected_links = <<'EOF';
This is a top-level paragraph.

> This is a first-level quoted paragraph

> This is a second-level quoted paragraph

> So is this

> Back to first-level

Back to top-level

EOF

my $expected_html2text = <<'EOF';
This is a top-level paragraph.
> This is a first-level quoted paragraph
>> This is a second-level quoted paragraph
>> So is this
> Back to first-level
Back to top-level
EOF

my $long_item = 'The quarterly report covers the budget, staffing, and equipment requests '
    . 'that each department submitted last month';
my $list_html = <<"EOF";
<p>Agenda:</p>
<ul>
  <li>$long_item</li>
  <li>Open questions<br>Next meeting</li>
</ul>
<ol>
  <li>$long_item</li>
  <li>Open questions<br>Next meeting</li>
</ol>
EOF

my $quoted_list_html = <<"EOF";
<p>Top-level paragraph</p>
<blockquote>
  <p>Quoted paragraph</p>
  <ul>
    <li>$long_item</li>
  </ul>
</blockquote>
EOF

my $layout_table_html = <<'EOF';
<table>
  <tr>
    <td>
      <p>Reply</p>
      <blockquote><p>Quoted message</p></blockquote>
      <p>Signature</p>
    </td>
  </tr>
</table>
EOF

my $quoted_table_html = <<'EOF';
<blockquote>
  <table border="1"><tr><td>Name</td><td>Value</td></tr></table>
  <p>Quoted paragraph</p>
</blockquote>
<p>Back to top-level</p>
EOF

my $table_cell_html = <<'EOF';
<table border="1">
  <tr>
    <td><blockquote>Quoted cell</blockquote></td>
    <td valign="bottom">Other cell</td>
  </tr>
</table>
<p>After table</p>
EOF

sub test_conversion
{
    my ($converter, $expected) = @_;
  SKIP: {
      if ($converter ne 'core' && !RT::Test->find_executable($converter)) {
          skip "Skipping $converter: Not installed", 10;
          return;
      }
      elsif ( $converter eq 'links' ) {
          my $links = RT::Test->find_executable($converter);
          if ( `$links -version` =~ /ELinks/ ) {
              skip "Skipping $converter: it's not links but elinks", 10;
              return;
          }
      }
      RT->Config->Set(HTMLFormatter => $converter);
      my $text = RT::Interface::Email::ConvertHTMLToText($html);
      is($text, $expected, "Got expected HTML->text conversion using $converter");

      $text = RT::Interface::Email::ConvertHTMLToText($list_html);
      unlike( $text, qr/^\s*>/m, "List items are not quoted using $converter" );

      $text = RT::Interface::Email::ConvertHTMLToText($quoted_list_html);
      my ($quoted) = $text =~ /^([^\n]*Quoted paragraph.*)/ms;
      my @quoted_lines = grep {/\S/} split /\n/, $quoted // '';
      ok( @quoted_lines && !grep( { !/^> / || /^>>/ } @quoted_lines ),
          "Every line of quoted list is quoted once using $converter" )
          or diag $text;

      $text = RT::Interface::Email::ConvertHTMLToText($layout_table_html);
      like( $text, qr/^>\s+Quoted message\s*$/m, "Blockquote in layout table is quoted using $converter" );
      like( $text, qr/^\s*Signature\s*$/m, "Text after blockquote in layout table is not quoted using $converter" );

      $text = RT::Interface::Email::ConvertHTMLToText($quoted_table_html);
      like( $text, qr/^>.*Name/m, "Table in blockquote is quoted using $converter" );
      like( $text, qr/^> Quoted paragraph\s*$/m, "Text after table in blockquote is quoted using $converter" );
      like( $text, qr/^Back to top-level\s*$/m, "Text after blockquote is not quoted using $converter" );

      $text = RT::Interface::Email::ConvertHTMLToText($table_cell_html);
      unlike( $text, qr/MARKER/, "No internal markers in table cell using $converter" );
      like( $text, qr/^After table\s*$/m, "Text after table is not quoted using $converter" );
    }
}

# Set environment variable to force creation of a new
# formatter each time.
$ENV{HARNESS_ACTIVE} = 1;

test_conversion('w3m', "$expected\n");  # w3m adds a blank line at the end
test_conversion('elinks', $expected);
test_conversion('links', $expected);
test_conversion('html2text', $expected_html2text);
test_conversion('lynx', $expected);
test_conversion('core', "Test HTML\n\n$expected\n");  # core adds title and blank line
done_testing();
1;
