
use strict;
use warnings;

use RT::Test tests => undef;

use RT::CustomField;
use RT::EmailParser;
use RT::Queue;
use RT::Ticket;
use_ok 'RT::Class';
use_ok 'RT::Topic';
use_ok 'RT::Article';

my ($url, $m) = RT::Test->started_ok;

# Variables to test return values
my ($ret, $msg);

# Create a test class
my $class = RT::Class->new($RT::SystemUser);
($ret, $msg) = $class->Create('Name' => 'tlaTestClass-'.$$,
                              'Description' => 'A general-purpose test class');
ok($ret, "Test class created");
my $class2 = RT::Class->new($RT::SystemUser);
($ret, $msg) = $class2->Create('Name' => 'tlaTestClass2-'.$$,
                              'Description' => 'Another general-purpose test class');
ok($ret, "Test class 2 created");


# Create a hierarchy of test topics
my $topic1 = RT::Topic->new($RT::SystemUser);
my $topic11 = RT::Topic->new($RT::SystemUser);
my $topic12 = RT::Topic->new($RT::SystemUser);
my $topic2 = RT::Topic->new($RT::SystemUser);
my $topic_class2= RT::Topic->new($RT::SystemUser);
my $gtopic = RT::Topic->new($RT::SystemUser);
($ret, $msg) = $topic1->Create('Parent' => 0,
                               'Name' => 'tlaTestTopic1-'.$$,
                               'ObjectType' => 'RT::Class',
                               'ObjectId' => $class->Id);
ok($ret, "Topic 1 created");
($ret, $msg) = $topic11->Create('Parent' => $topic1->Id,
                                'Name' => 'tlaTestTopic1.1-'.$$,
                                'ObjectType' => 'RT::Class',
                                'ObjectId' => $class->Id);
ok($ret, "Topic 1.1 created");
($ret, $msg) = $topic12->Create('Parent' => $topic1->Id,
                                'Name' => 'tlaTestTopic1.2-'.$$,
                                'ObjectType' => 'RT::Class',
                                'ObjectId' => $class->Id);
ok($ret, "Topic 1.2 created");
($ret, $msg) = $topic2->Create('Parent' => 0,
                               'Name' => 'tlaTestTopic2-'.$$,
                               'ObjectType' => 'RT::Class',
                               'ObjectId' => $class->Id);
ok($ret, "Topic 2 created");
($ret, $msg) = $topic_class2->Create('Parent' => 0,
                                     'Name' => 'tlaTestTopicClass2-'.$$,
                                     'ObjectType' => 'RT::Class',
                                     'ObjectId' => $class2->Id);
ok($ret, "Topic Class2 created");
($ret, $msg) = $gtopic->Create('Parent' => 0,
                               'Name' => 'tlaTestTopicGlobal-'.$$,
                               'ObjectType' => 'RT::System',
                               'ObjectId' => $RT::System->Id );
ok($ret, "Global Topic created");

# Create some article custom fields

my $questionCF = RT::CustomField->new($RT::SystemUser);
my $answerCF = RT::CustomField->new($RT::SystemUser);
($ret, $msg) = $questionCF->Create('Name' => 'Question-'.$$,
                                   'Type' => 'Text',
                                   'MaxValues' => 1,
                                   'LookupType' => 'RT::Class-RT::Article',
                                   'Description' => 'The question to be answered',
                                   'Disabled' => 0);
ok($ret, "Question CF created: $msg");
($ret, $msg) = $answerCF->Create('Name' => 'Answer-'.$$,
                                 'Type' => 'Text',
                                 'MaxValues' => 1,
                                 'LookupType' => 'RT::Class-RT::Article',
                                 'Description' => 'The answer to the question',
                                 'Disabled' => 0);
ok($ret, "Answer CF created: $msg");

# Attach the custom fields to our class
($ret, $msg) = $questionCF->AddToObject($class);
ok($ret, "Question CF added to class: $msg");
($ret, $msg) = $answerCF->AddToObject($class);
ok($ret, "Answer CF added to class: $msg");
my ($qid, $aid) = ($questionCF->Id, $answerCF->Id);

my %cvals = ('article1q' => 'Some question about swallows',
             'article1a' => 'Some answer about Europe and Africa',
             'article2q' => 'Another question about Monty Python',
             'article2a' => 'Romani ite domum',
             'article3q' => 'Why should I eat my supper?',
             'article3a' => 'There are starving children in Africa',
             'article4q' => 'What did Brian originally write?',
             'article4a' => 'Romanes eunt domus');

# Create an article or two with our custom field values.

my $article1 = RT::Article->new($RT::SystemUser);
my $article2 = RT::Article->new($RT::SystemUser);
my $article3 = RT::Article->new($RT::SystemUser);
my $article4 = RT::Article->new($RT::SystemUser);
($ret, $msg) = $article1->Create(Name => 'First article '.$$,
                                 Summary => 'blah blah 1',
                                 Class => $class->Id,
                                 Topics => [$topic1->Id],
                                 "CustomField-$qid" => $cvals{'article1q'},
                                 "CustomField-$aid" => $cvals{'article1a'},
                                 );
ok($ret, "article 1 created");
($ret, $msg) = $article2->Create(Name => 'Second article '.$$,
                                 Summary => 'foo bar 2',
                                 Class => $class->Id,
                                 Topics => [$topic11->Id],
                                 "CustomField-$qid" => $cvals{'article2q'},
                                 "CustomField-$aid" => $cvals{'article2a'},
                                 );
ok($ret, "article 2 created");
($ret, $msg) = $article3->Create(Name => 'Third article '.$$,
                                 Summary => 'ping pong 3',
                                 Class => $class->Id,
                                 Topics => [$topic12->Id],
                                 "CustomField-$qid" => $cvals{'article3q'},
                                 "CustomField-$aid" => $cvals{'article3a'},
                                 );
ok($ret, "article 3 created");
($ret, $msg) = $article4->Create(Name => 'Fourth article '.$$,
                                 Summary => 'hoi polloi 4',
                                 Class => $class->Id,
                                 Topics => [$topic2->Id],
                                 "CustomField-$qid" => $cvals{'article4q'},
                                 "CustomField-$aid" => $cvals{'article4a'},
                                 );
ok($ret, "article 4 created");

# Create a ticket.
my $parser = RT::EmailParser->new();
$parser->ParseMIMEEntityFromScalar('From: root@localhost
To: rt@example.com
Subject: test ticket for articles

This is some form of new request.
May as well say something about Africa.');

my $ticket = RT::Ticket->new($RT::SystemUser);
my $obj;
($ret, $obj, $msg) = $ticket->Create(Queue => 'General',
                                     Subject => 'test ticket for articles '.$$,
                                     MIMEObj => $parser->Entity);
ok($ret, "Test ticket for articles created: $msg");


#### Right.  That's our data.  Now begin the real testing.

isa_ok($m, 'Test::WWW::Mechanize');
ok($m->login, 'logged in');
$m->follow_link_ok( { text => 'Articles', url_regex => qr!^/Articles/index.html! },
    'UI -> Articles' );

$m->content_contains($article3->Name);
$m->follow_link_ok( {text => $article3->Name}, 'Articles -> '. $article3->Name );
$m->title_is("Article #" . $article3->Id . ": " . $article3->Name);
$m->follow_link_ok( { text => 'Modify'}, 'Article -> Modify' );

{
$m->content_like(qr/Refers to/, "found links edit box");
my $ticket_id = $ticket->Id;
my $turi = "t:$ticket_id";
my $a1uri = 'a:'.$article1->Id;
$m->submit_form(form_name => 'EditArticle',
                fields => { $article3->Id.'-RefersTo' => $turi,
                            'RefersTo-'.$article3->Id => $a1uri },
                button => 'Submit',
                );

$m->content_contains("Article " . $article3->Id . " refers to Ticket $ticket_id.", "Ticket linkto was created");
$m->content_contains("Article " . $article1->Id . " refers to Article " . $article3->Id . ".", "Article linkfrom was created");
}

# Now try to extract an article from a link.
$m->get_ok($url."/Ticket/Display.html?id=".$ticket->Id, 
           "Loaded ticket display");
$m->content_like(qr/Extract Article/, "Article extraction link shows up");
$m->follow_link_ok( { text => 'Extract Article' }, '-> Extract Article' );
$m->content_contains($class->Name);
$m->follow_link_ok( { text => $class->Name }, 'Extract Article -> '. $class->Name );
$m->content_like(qr/Select topics for this article/i, 'selecting topic');
$m->form_number(3);
$m->set_visible([option => $topic1->Name]);
$m->submit;
$m->form_number(3);
$m->set_visible([option => $answerCF->Name]);
$m->click();
$m->title_like(qr/Create a new article/, "got edit page from extraction");
$m->submit_form(form_name => 'EditArticle', fields => { Name => 'more testing' }, button => 'Submit');
$m->title_like(qr/Modify article/);
$m->follow_link_ok( { text => 'Display' }, '-> Display' );
$m->content_like(qr/Africa/, "Article content exist");
$m->content_contains($ticket->Subject,
                     "Article references originating ticket");

diag("Test creating a ticket in Class2 and make sure we don't see Class1 Topics") if $ENV{TEST_VERBOSE};
{
$m->follow_link_ok( { text => 'Articles', url_regex => qr!^/Articles/! },
    'UI -> Articles' );
$m->follow_link_ok( {text => 'Create' }, 'Articles -> New Article' );
$m->submit_form_ok( { form_id => 'EditArticle', fields => { Class => $class2->Id, ClassChanged => 1 } } );
$m->content_lacks( $topic1->Name, "Topic1 from Class1 isn't shown" );
$m->content_lacks( $topic11->Name, "Topic11 from Class1 isn't shown" );
$m->content_lacks( $topic12->Name, "Topic12 from Class1 isn't shown" );
$m->content_lacks( $topic2->Name, "Topic2 from Class1 isn't shown" );
$m->content_contains( $gtopic->Name, "Global Topic is shown" );
$m->content_contains( $topic_class2->Name, "Class2 topic is shown" );
}

diag "Test a basic article create";
{
    $m->follow_link_ok( { text => 'Create', url_regex => qr!^/Articles/Article/Edit.html! },
        'Load create article page' );
    $m->title_like(qr/Create/);
    $m->submit_form(form_name => 'EditArticle', fields => { Name => 'Testing Basic Create', Class =>$class2->Id }, button => 'Submit');
    $m->title_like(qr/Modify article/);
    is( $m->dom->at('select[name=Class]')->val, $class2->Id, "Current class is selected" );
}

my $class_a = RT::Class->new( RT->SystemUser );
ok( ( $class_a->Create( Name => 'class a' ) )[0], 'created class a' );
my $class_b = RT::Class->new( RT->SystemUser );
ok( ( $class_b->Create( Name => 'class b' ) )[0], 'created class b' );

my $article_cf = RT::Test->load_or_create_custom_field( Name => 'article cf', Type => 'FreeformSingle', LookupType => 'RT::Class-RT::Article' );
ok( ( $article_cf->AddToObject($_) )[0], 'applied article cf to ' . $_->Name ) for $class_a, $class_b;

my $link_target = RT::Test->create_ticket( Queue => 'General', Subject => 'link target' );

my $article = RT::Article->new( RT->SystemUser );
ok( ( $article->Create( Class => $class_a->id, Name => 'submit test article' ) )[0], 'created article' );

diag 'the article page changes nothing without its submit button';
{
    my $cf_arg = 'Object-RT::Article-' . $article->id . '-CustomField-' . $article_cf->id . '-Value';
    $m->get_ok( '/Articles/Article/Edit.html?id=' . $article->id . '&Class=' . $class_b->id );
    $article->Load( $article->id );
    is( $article->Class, $class_a->id, 'class not changed' );

    $m->get_ok( '/Articles/Article/Edit.html?id='
            . $article->id
            . "&Name=changed&$cf_arg=changed&$cf_arg-Magic=1&"
            . $article->id
            . '-RefersTo='
            . $link_target->URI );
    $article->Load( $article->id );
    is( $article->Name, 'submit test article', 'name not changed' );
    is( $article->FirstCustomFieldValue( $article_cf->id ), undef, 'custom field not changed' );
    is( $article->RefersTo->Count, 0, 'link not added' );

    $m->get_ok( '/Articles/Article/Edit.html?id=new&Class='
            . $class_a->id
            . '&Name=no-submit-article&Summary=no-submit&SortOrder=0&Disabled=0' );
    my $new_article = RT::Article->new( RT->SystemUser );
    $new_article->LoadByCols( Name => 'no-submit-article' );
    ok( !$new_article->id, 'article not created' );

    $m->get_ok( '/Articles/Article/Edit.html?id=' . $article->id );
    $m->submit_form_ok(
        {   form_name => 'EditArticle',
            fields    => { Name => 'changed', $cf_arg => 'changed' },
            button    => 'Submit',
        },
        'submitted the article form'
    );
    $article->Load( $article->id );
    is( $article->Name, 'changed', 'name changed on submit' );
    is( $article->FirstCustomFieldValue( $article_cf->id ), 'changed', 'custom field changed on submit' );
}

diag 'Article topic names in the article chooser are escaped';
{
    my $xss = RT::Test->xss_payload;

    my $topic_queue = RT::Test->load_or_create_queue( Name => 'Topic escaping' );
    ok( $topic_queue->id, 'created a queue' );

    my $topic_class = RT::Class->new( RT->SystemUser );
    my ( $ok, $msg ) = $topic_class->Create( Name => 'Escaping' );
    ok( $ok, "created an article class: $msg" );
    ( $ok, $msg ) = $topic_class->AddToObject($topic_queue);
    ok( $ok, "applied the article class to the queue: $msg" );

    my $queues_topic = RT::Topic->new( RT->SystemUser );
    ( $ok, $msg ) = $queues_topic->Create(
        Name       => 'Queues',
        Parent     => 0,
        ObjectType => 'RT::System',
        ObjectId   => 1,
    );
    ok( $ok, "created the Queues topic: $msg" );

    my $queue_topic = RT::Topic->new( RT->SystemUser );
    ( $ok, $msg ) = $queue_topic->Create(
        Name       => $topic_queue->Name,
        Parent     => $queues_topic->id,
        ObjectType => 'RT::System',
        ObjectId   => 1,
    );
    ok( $ok, "created the topic for the queue: $msg" );

    my $topic = RT::Topic->new( RT->SystemUser );
    ( $ok, $msg ) = $topic->Create(
        Name       => "Topic $xss",
        Parent     => $queue_topic->id,
        ObjectType => 'RT::Class',
        ObjectId   => $topic_class->id,
    );
    ok( $ok, "created a topic with markup in its name: $msg" );

    my $topic_ticket = RT::Test->create_ticket( Queue => $topic_queue->id, Subject => 'Escaping of topic names' );
    ok( $topic_ticket->id, 'created a ticket' );

    $m->get_ok( $url . '/Ticket/Update.html?Action=Respond&id=' . $topic_ticket->id );
    $m->no_injected_markup_ok('article topic chooser');

    my $option = 'select[name="Articles-Include-Topic"] option:not([value=""])';
    ok( $m->dom->at($option), 'ticket update page renders the topic chooser' );
    $m->dom_attr_is( $option, 'value', $topic->id, 'topic option value is the topic id' );
    $m->dom_text_is( $option, $topic->Name, 'topic name is rendered as text' );

    diag 'Article choosers auto submit through the built-in handler only';

    my %chooser = (
        'article chooser'       => 'select#select-article',
        'topic chooser'         => 'select[name="Articles-Include-Topic"]',
        'topic article chooser' => 'select[name="IncludeArticleId"]:not(#select-article)',
    );

    my $update_url = $url . '/Ticket/Update.html?Action=Respond&id=' . $topic_ticket->Id
        . '&Articles-Include-Topic=' . $topic->Id;

    # An attribute breakout is covered too, as the second value closes the onchange.
    for my $action ( undef, "alert('AUTO_SUBMIT_CANARY')", q{x" onmouseover="alert('AUTO_SUBMIT_CANARY')} ) {
        my $uri = URI->new($update_url);
        $uri->query_form( $uri->query_form, ArticleAutoSubmitAction => $action ) if defined $action;
        $m->get_ok($uri);

        for my $name ( sort keys %chooser ) {
            my $select = $m->dom->at( $chooser{$name} );
            ok( $select, "ticket update page renders the $name" );
            is( $select->attr('onchange'), 'articleAutoSubmit(this)', "$name onchange is the built-in action" );
            is( $select->attr('onmouseover'), undef, "$name has no injected attribute" );
        }
        unlike( $m->dom->at('div.articles-select-article'), qr/AUTO_SUBMIT_CANARY/,
            'no request-supplied action reaches the article choosers' );
    }
}

done_testing;
