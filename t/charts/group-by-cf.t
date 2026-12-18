use strict;
use warnings;

use RT::Test tests => undef;
use RT::Ticket;

my $q = RT::Test->load_or_create_queue( Name => 'General' );
ok $q && $q->id, 'loaded or created queue';
my $queue = $q->Name;

my $cf = RT::CustomField->new(RT->SystemUser);
my ($id,$msg) = $cf->Create(Name => 'Test', Type => 'Freeform', MaxValues => '1', Queue => $q->id);
ok $id, $msg;
my $cfid = $cf->id;


my @tickets = RT::Test->create_tickets(
    {},
    { Subject => 't1', Status => 'new', CustomFields => { Test => 'a' } },
    { Subject => 't2', Status => 'open', CustomFields => { Test => 'b' } },
);

use_ok 'RT::Report::Tickets';

{
    my $report = RT::Report::Tickets->new( RT->SystemUser );
    my %columns = $report->SetupGroupings(
        Query    => 'Queue = '. $q->id,
        GroupBy  => ["CF.{$cfid}"], # TODO: CF.{Name} is not supported at the moment
        Function => ['COUNT'],
    );
    $report->SortEntries;

    my @colors = RT->Config->Get("ChartColors");
    my $expected = {
        'thead' => [ {
                'cells' => [
                    { 'value' => 'Custom field Test', 'type' => 'head' },
                    { 'rowspan' => 1, 'value' => 'Ticket count', 'type' => 'head', 'color' => $colors[0] },
                ],
        } ],
       'tfoot' => [ {
            'cells' => [
                { 'colspan' => 1, 'value' => 'Total', 'type' => 'label' },
                { 'value' => 2, 'type' => 'value' },
            ],
            'even' => 1
        } ],
       'tbody' => [
            {
                'cells' => [
                    { 'value' => 'a', 'type' => 'label' },
                    { 'query' => "(CF.{$cfid} = 'a')", 'value' => '1', 'type' => 'value' },
                ],
                'even' => 1
            },
            {
                'cells' => [
                    { 'value' => 'b', 'type' => 'label' },
                    { 'query' => "(CF.{$cfid} = 'b')", 'value' => '1', 'type' => 'value' },
                ],
                'even' => 0
            },
        ]
    };

    my %table = $report->FormatTable( %columns );
    is_deeply( \%table, $expected, "basic table" );
}

diag 'FormatTable escapes the cells it builds for html, but not for text';
{
    my $xss = RT::Test->xss_payload;

    my $escaping_queue = RT::Test->load_or_create_queue( Name => 'FormatTable escaping' );
    ok( $escaping_queue->id, 'created a queue' );

    my $cf = RT::CustomField->new( RT->SystemUser );
    my ( $ok, $msg ) = $cf->Create(
        Name       => "Ticket CF $xss",
        Type       => 'Freeform',
        MaxValues  => 1,
        LookupType => RT::Ticket->CustomFieldLookupType,
    );
    ok( $ok, "created a ticket custom field with markup in its name: $msg" );
    ( $ok, $msg ) = $cf->AddToObject($escaping_queue);
    ok( $ok, "applied the custom field to the queue: $msg" );

    my $ticket = RT::Test->create_ticket(
        Queue                    => $escaping_queue->id,
        Subject                  => 'Escaping of generated labels',
        'CustomField-' . $cf->id => "Value $xss",
    );
    ok( $ticket->id, 'created a ticket' );

    my $format_table = sub {
        my $format  = shift;
        my $report  = RT::Report::Tickets->new( RT->SystemUser );
        my %columns = $report->SetupGroupings(
            Query    => 'Queue = ' . $escaping_queue->id,
            GroupBy  => [ 'CF.{' . $cf->id . '}' ],
            Function => ['COUNT'],
        );
        $report->SortEntries;
        my %table = $report->FormatTable( %columns, $format ? ( Format => $format ) : () );
        return ( $table{thead}[0]{cells}[0]{value}, $table{tbody}[0]{cells}[0]{value} );
    };

    my ( $head, $label ) = $format_table->();
    like( $head, qr/&lt;img/, 'header cell escapes the custom field name' );
    unlike( $head, qr/<img/, 'header cell carries no markup' );
    like( $label, qr/&lt;img/, 'label cell escapes the custom field value' );
    unlike( $label, qr/<img/, 'label cell carries no markup' );

    ( $head, $label ) = $format_table->('text');
    like( $head, qr/\Q@{[ $cf->Name ]}\E/, 'text format keeps the header as stored' );
    is( $label, "Value $xss", 'text format keeps the label cell as stored' );
}

done_testing;
