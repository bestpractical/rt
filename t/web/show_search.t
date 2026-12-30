use strict;
use warnings;

use RT::Test tests => undef, plugins => ['RT::Extension::ShowSearchTest'];
use JSON qw(from_json);

my ($baseurl, $m) = RT::Test->started_ok;
ok $m->login, 'logged in as root';

# Create test tickets
my $ticket1 = RT::Test->create_ticket(
    Queue   => 'General',
    Subject => 'Test ticket one for shortcode search',
);

my $ticket2 = RT::Test->create_ticket(
    Queue   => 'General',
    Subject => 'Test ticket two for shortcode search',
);

# Create a shortener for a search query
# Use LoadOrCreate to ensure consistent code generation with ShortenSearchQuery
my $shortener = RT::Shortener->new( RT->SystemUser );
my $format = q{'<a href="__WebPath__/Ticket/Display.html?id=__id__">__id__</a>/TITLE:#','<a href="__WebPath__/Ticket/Display.html?id=__id__">__Subject__</a>/TITLE:Subject'};
my $u = URI->new();
$u->query_form(
    Format      => $format,
    Order       => 'ASC',
    OrderBy     => 'id',
    Query       => 'Queue="General"',
    RowsPerPage => 50,
);
my ($id, $msg) = $shortener->LoadOrCreate( Content => $u->query );
ok( $id, "Created shortener: $msg" );
my $sc = $shortener->Code;
ok( $sc, "Got short code: $sc" );

diag "Test ShowSearch with valid short code";
{
    $m->get_ok( $baseurl . '/ShowSearchTest.html?sc=' . $sc );
    $m->content_contains( 'ShowSearch Short Code Test', 'Test page title present' );
    $m->content_contains( 'Test ticket one for shortcode search', 'First ticket found in results' );
    $m->content_contains( 'Test ticket two for shortcode search', 'Second ticket found in results' );

    # Verify the htmx target uses rt-... prefix (in reload link)
    $m->content_like( qr/hx-target="#rt-([-\w]{36})"/, 'htmx target uses guid prefix' );

    # Verify the search param uses sc= (in reload link)
    $m->content_like( qr/hx-get="[^"]*\?sc=\Q$sc\E/, 'htmx get URL uses sc parameter' );
}

diag "Test ShowSearch with invalid short code";
{
    $m->get_ok( $baseurl . '/ShowSearchTest.html?sc=invalidcode123' );
    $m->content_contains( 'Search not found', 'Invalid short code shows error message' );

    # ExpandShortenerCode logs a warning each time the code is looked up and
    # not found: once for the page itself and once from ShowSearch.
    $m->next_warning_like( qr/Could not find short URL code invalidcode123/,
        'Warning logged for unknown short code' );
    $m->next_warning_like( qr/Could not find short URL code invalidcode123/,
        'Second warning logged for unknown short code' );

    # ShowSearch logs an additional warning about the failed expansion
    $m->next_warning_like( qr/Short code 'invalidcode123' did not expand/,
        'Warning logged for the failed expansion' );
}

diag "Test ShowSearch with no parameters";
{
    $m->get_ok( $baseurl . '/ShowSearchTest.html' );
    $m->content_contains( 'No short code provided', 'Page shows message when no sc provided' );
}

diag "Test ShowSearch pagination with short code";
{
    # Create a shortener with only 1 row per page to test pagination
    my $paging_shortener = RT::Shortener->new( RT->SystemUser );
    my $paging_u = URI->new();
    $paging_u->query_form(
        Format      => $format,
        Order       => 'ASC',
        OrderBy     => 'id',
        Query       => 'Queue="General"',
        RowsPerPage => 1,
    );
    my ($paging_id, $paging_msg) = $paging_shortener->LoadOrCreate( Content => $paging_u->query );
    ok( $paging_id, "Created paging shortener: $paging_msg" );
    my $paging_sc = $paging_shortener->Code;

    $m->get_ok( $baseurl . '/ShowSearchTest.html?sc=' . $paging_sc );
    $m->content_contains( 'ShowSearch Short Code Test', 'Test page title present' );

    # With 2 tickets and 1 row per page, we should have pagination
    $m->content_like( qr/class="pagination/, 'Pagination controls present' );

    # Check that pagination uses htmx with well-formed URL (no double ?)
    $m->content_like( qr/hx-get="[^"?]*\?[^"?]*Page=2/, 'Pagination link to page 2 present with htmx and single ?' );
    $m->content_like( qr/hx-target="#rt-([-\w]{36})"/, 'Pagination uses correct htmx target' );

    # Page 1 should show ticket 1 (ordered by id ASC), not ticket 2
    $m->content_contains( 'Test ticket one for shortcode search', 'Page 1 shows first ticket' );
    $m->content_lacks( 'Test ticket two for shortcode search', 'Page 1 does not show second ticket' );

    # Now request page 2 directly via the htmx endpoint to verify pagination actually works
    $m->get_ok( $baseurl . '/Views/Component/SavedSearch?sc=' . $paging_sc . '&ShowPagination=1&Page=2' );
    $m->content_contains( 'Test ticket two for shortcode search', 'Page 2 shows second ticket' );
    $m->content_lacks( 'Test ticket one for shortcode search', 'Page 2 does not show first ticket' );
}

diag "Test ShowSearch column header sorting";
{
    # Use the original shortener which has both tickets visible
    $m->get_ok( $baseurl . '/ShowSearchTest.html?AllowSorting=1&sc=' . $sc );

    # Verify column headers have sort links with htmx attributes
    $m->content_like(
        qr/hx-get="[^"]*OrderBy=id[^"]*"[^>]*hx-target="#rt-[-\w]{36}"/,
        'Column header has htmx sort link with correct target'
    );

    # Verify sort links include necessary parameters
    $m->content_like(
        qr/hx-get="[^"]*Order=(?:ASC|DESC)[^"]*OrderBy=/,
        'Sort link includes Order and OrderBy parameters'
    );

    # The initial search is sorted by id ASC, so clicking # should toggle to DESC
    # Test the htmx endpoint directly with sort parameters
    $m->get_ok( $baseurl . '/Views/Component/SavedSearch?sc=' . $sc . '&AllowSorting=1&Order=DESC&OrderBy=id' );

    # Results should be in descending order - ticket 2 before ticket 1
    my $content = $m->content;
    my ($pos1) = $content =~ /Test ticket one.*?(\d+)/s;
    my ($pos2) = $content =~ /Test ticket two.*?(\d+)/s;

    # Both tickets should still be present
    $m->content_contains( 'Test ticket one for shortcode search', 'First ticket present after DESC sort' );
    $m->content_contains( 'Test ticket two for shortcode search', 'Second ticket present after DESC sort' );

    # Verify sort icon is present (sort-down for DESC)
    $m->content_like( qr/sort-down/, 'DESC sort icon present after sorting' );
}

diag "Test ShowSearch sorting with pagination";
{
    # Reuse the paging shortener from pagination test (1 row per page)
    my $paging_shortener = RT::Shortener->new( RT->SystemUser );
    my $paging_u = URI->new();
    $paging_u->query_form(
        Format      => q{'<a href="__WebPath__/Ticket/Display.html?id=__id__">__id__</a>/TITLE:#','<a href="__WebPath__/Ticket/Display.html?id=__id__">__Subject__</a>/TITLE:Subject'},
        Order       => 'ASC',
        OrderBy     => 'id',
        Query       => 'Queue="General"',
        RowsPerPage => 1,
    );
    my ($paging_id) = $paging_shortener->LoadOrCreate( Content => $paging_u->query );
    ok( $paging_id, "Loaded paging shortener" );
    my $paging_sc = $paging_shortener->Code;

    # Request page 2 with DESC sort - should show ticket 1 (lower id comes second in DESC order)
    $m->get_ok( $baseurl . '/Views/Component/SavedSearch?sc=' . $paging_sc . '&ShowPagination=1&AllowSorting=1&Order=DESC&OrderBy=id&Page=2' );

    # With DESC order and page 2, we should see ticket 1 (the lower id)
    $m->content_contains( 'Test ticket one for shortcode search', 'Page 2 with DESC sort shows first ticket' );
    $m->content_lacks( 'Test ticket two for shortcode search', 'Page 2 with DESC sort does not show second ticket' );

    # Verify sort icon is shown for the sorted column
    $m->content_like( qr/sort-down/, 'DESC sort icon shown on page 2' );

    # Verify sort links include the current page
    $m->content_like(
        qr/hx-get="[^"]*Page=2[^"]*"/,
        'Sort links include current page parameter'
    );

    # The pagination link should have a NEW shortener code (with sort embedded)
    # Extract the pagination link for page 1
    my ($page1_url) = $m->content =~ /hx-get="([^"]*Page=1[^"]*)"/;
    ok( $page1_url, 'Found pagination link to page 1' );

    # The URL should have sc= parameter (shortener code)
    like( $page1_url, qr/sc=/, 'Pagination link has shortener code' );

    # Request page 1 via the pagination link (this tests the shortener contains the sort)
    # Unescape HTML entities
    $page1_url =~ s/&amp;/&/g;
    $page1_url =~ s/&#38;/&/g;
    $m->get_ok( $baseurl . $page1_url );

    # Page 1 with DESC sort should show ticket 2 (higher id comes first in DESC order)
    $m->content_contains( 'Test ticket two for shortcode search', 'Page 1 via pagination shows second ticket (DESC order)' );
    $m->content_lacks( 'Test ticket one for shortcode search', 'Page 1 via pagination does not show first ticket' );

    # Sort icon should STILL be present - sort was preserved in shortener
    $m->content_like( qr/sort-down/, 'DESC sort icon preserved after pagination' );
}

diag "Test sort URL format is well-formed";
{
    $m->get_ok( $baseurl . '/ShowSearchTest.html?sc=' . $sc );

    # Sort links should have proper URL format with single ? separator
    # The URL should be like /Views/Component/SavedSearch?Order=...&OrderBy=...
    $m->content_like(
        qr{hx-get="/Views/Component/SavedSearch\?[^"]+"},
        'Sort link URL has proper format with single ? separator'
    );

    # Should NOT have malformed URLs like /Views/Component/SavedSearchOrder=
    $m->content_unlike(
        qr{hx-get="/Views/Component/SavedSearchOrder=},
        'Sort link URL does not have missing ? separator'
    );
}

diag "Test Rows override preserved through pagination with SavedSearch";
{
    # Create a saved search via the web UI (like search_shortener.t)
    $m->get_ok('/Search/Build.html?Query=Queue="General"');
    $m->submit_form_ok(
        {   form_name => 'BuildQuery',
            fields    => { SavedSearchName => 'rows_test_search' },
            button    => 'SavedSearchSave',
        },
        'Created saved search'
    );

    # Get the saved search ID from the form (like saved_search_context.t)
    my $saved_search_id = $m->form_name('BuildQuery')->value('SavedSearchId');
    ok($saved_search_id, "Got saved search ID: $saved_search_id");

    # Load the saved search to verify it exists and check its RowsPerPage
    my $search = RT::SavedSearch->new( RT->SystemUser );
    $search->Load($saved_search_id);
    ok($search->Id, "Loaded saved search");

    my $content = $search->Content;
    my $saved_rows = $content->{RowsPerPage} // 50;
    ok($saved_rows >= 2, "Saved search has RowsPerPage >= 2 (actual: $saved_rows)");

    # Now test ShowSearch with Rows=1 override (simulating MyRT behavior)
    # This is what happens when MyRT displays a saved search with a Rows override
    $m->get_ok( $baseurl . '/Views/Component/SavedSearch?SavedSearch=' . $saved_search_id . '&ShowPagination=1&AllowSorting=1&Rows=1' );

    # With Rows=1 override, only first ticket should be visible
    $m->content_contains( 'Test ticket one for shortcode search', 'Page 1 shows first ticket with Rows=1 override' );
    $m->content_lacks( 'Test ticket two for shortcode search', 'Page 1 does not show second ticket (Rows=1 override applied)' );

    # Extract pagination link for page 2 - it should have both SavedSearch and sc params
    my ($page2_url) = $m->content =~ /hx-get="([^"]*Page=2[^"]*)"/;
    ok( $page2_url, 'Found pagination link to page 2' );

    # Verify the pagination link has both SavedSearch and sc (shortener code)
    like( $page2_url, qr/SavedSearch=/, 'Pagination link includes SavedSearch parameter' );
    like( $page2_url, qr/sc=/, 'Pagination link includes sc (shortener) parameter' );

    # Request page 2 via pagination link
    $page2_url =~ s/&amp;/&/g;
    $page2_url =~ s/&#38;/&/g;
    $m->get_ok( $baseurl . $page2_url );

    # Page 2 should show only ticket 2 (Rows=1 override preserved via shortener)
    # If the fix works, sc's RowsPerPage=1 takes precedence over saved search's RowsPerPage=50
    $m->content_contains( 'Test ticket two for shortcode search', 'Page 2 shows second ticket' );
    $m->content_lacks( 'Test ticket one for shortcode search', 'Page 2 does not show first ticket (Rows override preserved via sc)' );
}

diag "Saved search options are validated server side";
{
    my $search = RT::SavedSearch->new( RT->SystemUser );
    my ($search_id) = $search->Create(
        Name        => 'options validation search',
        Type        => 'Ticket',
        PrincipalId => RT->System->Id,
        Content     => { Query => 'Queue = "General"', Format => $format },
    );
    ok( $search_id, "Created system saved search: $search_id" );

    # The options modal constrains these with a <select>, so the server must do
    # its own checking of whatever actually arrives.
    my %rejected = (
        SearchRefreshInterval => '10s[window.RT_XSS_CANARY=1], click',
        SearchDisplayMode     => 'Calendar"><script>window.RT_XSS_CANARY=1</script>',
        CalendarColorMode     => 'status; window.RT_XSS_CANARY=1',
    );

    for my $option ( sort keys %rejected ) {
        $m->post_ok(
            $baseurl . '/Helpers/SavedSearchOptions',
            { SavedSearchId => $search_id, $option => $rejected{$option} },
        );

        my $reloaded = RT::SavedSearch->new( RT->SystemUser );
        $reloaded->Load($search_id);
        is( $reloaded->GetOption($option), undef, "$option was not stored" );

        $m->next_warning_like(
            qr/Unable to update \Q$option\E from .*: Invalid value for \Q$option\E/,
            "$option rejection was logged" );
    }

    # Sending an option twice arrives as an array reference, which is not a
    # valid value for any of these either.
    $m->post_ok(
        $baseurl . '/Helpers/SavedSearchOptions',
        [   SavedSearchId         => $search_id,
            SearchRefreshInterval => 120,
            SearchRefreshInterval => '10s[window.RT_XSS_CANARY=1], click',
        ],
    );

    my $after_duplicate = RT::SavedSearch->new( RT->SystemUser );
    $after_duplicate->Load($search_id);
    is( $after_duplicate->GetOption('SearchRefreshInterval'), undef,
        'A duplicated SearchRefreshInterval was not stored' );

    $m->next_warning_like(
        qr/Unable to update SearchRefreshInterval from .*: Invalid value for SearchRefreshInterval/,
        'Duplicated SearchRefreshInterval rejection was logged' );

    # Valid values still store, so the checks above are not blanket rejection.
    my %accepted = (
        SearchRefreshInterval => 120,
        SearchDisplayMode     => 'Calendar',
        CalendarColorMode     => 'status',
    );

    for my $option ( sort keys %accepted ) {
        $m->post_ok(
            $baseurl . '/Helpers/SavedSearchOptions',
            { SavedSearchId => $search_id, $option => $accepted{$option} },
        );

        my $reloaded = RT::SavedSearch->new( RT->SystemUser );
        $reloaded->Load($search_id);
        is( $reloaded->GetOption($option), $accepted{$option}, "$option was stored" );
    }
}

diag "Refresh interval is bounded interval data, not htmx trigger syntax";
{
    my $search = RT::SavedSearch->new( RT->SystemUser );
    my ($search_id) = $search->Create(
        Name        => 'refresh rendering search',
        Type        => 'Ticket',
        PrincipalId => RT->System->Id,
        Content     => { Query => 'Queue = "General"', Format => $format },
    );
    ok( $search_id, "Created system saved search: $search_id" );

    # A valid interval produces the auto-refresh trigger, so we know the
    # SearchRefreshInterval option reaches hx-trigger at all.
    ok( $search->SetOption( SearchRefreshInterval => 120 ), 'Set refresh interval to 120' );

    $m->get_ok( $baseurl . '/Views/Component/SavedSearch?SavedSearch=' . $search_id );
    my $trigger = from_json( $m->res->header('HX-Trigger') // '{}' );
    is( $trigger->{triggerChanged}, 'reload consume, every 120s[checkRefreshState(this)]',
        'Valid interval renders the expected htmx trigger' );

    # Rendering checks the stored value for itself, so a value already in the
    # database from before the options were validated is still handled.
    my $content = $search->Content;
    $content->{SearchRefreshInterval} = '10s[window.RT_XSS_CANARY=1], click';
    ok( $search->_SetContent($content), 'Stored a refresh interval bypassing validation' );

    $m->get_ok( $baseurl . '/Views/Component/SavedSearch?SavedSearch=' . $search_id );
    $trigger = from_json( $m->res->header('HX-Trigger') // '{}' );
    ok( !exists $trigger->{triggerChanged},
        'No auto-refresh trigger is emitted for an unusable refresh interval' );
    unlike( $m->res->header('HX-Trigger'), qr/RT_XSS_CANARY/,
        'Stored refresh value does not reach the HX-Trigger header' );
    $m->content_unlike( qr/RT_XSS_CANARY/,
        'Stored refresh value does not reach the widget body' );

    $m->next_warning_like( qr/Ignoring unusable SearchRefreshInterval in saved search $search_id/,
        'Unusable stored refresh interval was logged' );

    # The options modal reads the same stored value back to preselect the
    # dropdown, and must not compare it numerically.
    $m->get_ok( $baseurl . '/Helpers/SavedSearchOptions?SavedSearchId=' . $search_id );
    $m->content_unlike( qr/RT_XSS_CANARY/,
        'Stored refresh value does not reach the options modal' );

    # A dashboard is the victim path from the report: a full page render, which
    # also builds the widget's title link out of the same search content.
    my $dashboard = RT::Dashboard->new( RT->SystemUser );
    my ($dashboard_id) = $dashboard->Create(
        Name        => 'refresh rendering dashboard',
        PrincipalId => RT->System->Id,
        Content     => {
            Elements => [
                {   Layout   => 'col-md-12',
                    Elements => [
                        [   {   portlet_type => 'search',
                                id           => $search_id,
                                description  => 'Ticket: refresh rendering search',
                            }
                        ],
                    ],
                },
            ],
        },
    );
    ok( $dashboard_id, "Created dashboard: $dashboard_id" );

    $m->get_ok( $baseurl . '/Dashboards/' . $dashboard_id . '/refresh%20rendering%20dashboard' );
    $m->content_unlike( qr/RT_XSS_CANARY/,
        'Stored refresh value does not reach the dashboard page' );

    $m->next_warning_like( qr/Ignoring unusable SearchRefreshInterval in saved search $search_id/,
        'Dashboard render logged the unusable refresh interval' );
}

diag "Option selects are built from the values RT accepts";
{
    my $search = RT::SavedSearch->new( RT->SystemUser );
    my ($search_id) = $search->Create(
        Name        => 'option select search',
        Type        => 'Ticket',
        PrincipalId => RT->System->Id,
        Content     => { Query => 'Queue = "General"', Format => $format },
    );
    ok( $search_id, "Created system saved search: $search_id" );

    my @cases = (
        { Option => 'SearchDisplayMode', Values => \@RT::SavedSearch::SEARCH_DISPLAY_MODES },
        { Option => 'CalendarColorMode', Values => \@RT::SavedSearch::CALENDAR_COLOR_MODES },
    );

    $m->get_ok( $baseurl . '/Helpers/SavedSearchOptions?SavedSearchId=' . $search_id );

    for my $case (@cases) {
        my $select = $m->dom->at( 'select[name="' . $case->{Option} . '"]' );
        ok( $select, "Found the $case->{Option} select" );

        my @values = map { $_->attr('value') } $select->find('option')->each;
        is_deeply( \@values, $case->{Values},
            "$case->{Option} offers exactly the values SetOption accepts" );
    }

    # The stored value is the one marked selected.
    ok( $search->SetOption( SearchDisplayMode => 'Calendar' ), 'Set display mode to Calendar' );
    ok( $search->SetOption( CalendarColorMode => 'status' ),   'Set color mode to status' );

    $m->get_ok( $baseurl . '/Helpers/SavedSearchOptions?SavedSearchId=' . $search_id );

    for my $case ( [ SearchDisplayMode => 'Calendar' ], [ CalendarColorMode => 'status' ] ) {
        my ( $option, $stored ) = @$case;
        my @selected = map { $_->attr('value') }
            $m->dom->find( 'select[name="' . $option . '"] option[selected]' )->each;
        is_deeply( \@selected, [$stored], "$option preselects only the stored value" );
    }
}

done_testing;
