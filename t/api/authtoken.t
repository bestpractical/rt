use strict;
use warnings;

use RT::Test tests => undef;

use RT::AuthToken;

diag 'Auth string formats';
{
    my $secret = 'a' x 32;
    is_deeply( [ RT::AuthToken->ParseAuthString("1-14-$secret") ], [ 14, $secret ], 'Parses an auth string' );
    for my $bad (
        "2-14-$secret",         "7-14-$secret", "1-14-7-$secret", "1-x-$secret",
        "1-14-" . ( 'a' x 31 ), "14-$secret",   ''
        )
    {
        is_deeply( [ RT::AuthToken->ParseAuthString($bad) ], [], "Rejects '$bad'" );
    }
}

done_testing;
