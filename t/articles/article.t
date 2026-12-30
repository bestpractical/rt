
use strict;
use warnings;

use RT::Test tests => undef;

use_ok 'RT::Articles';
use_ok 'RT::Classes';
use_ok 'RT::Class';

my $CLASS = 'ArticleTest-'.$$;

my $user = RT::CurrentUser->new('root');

my $class = RT::Class->new($user);


my ($id, $msg) = $class->Create(Name =>$CLASS);
ok ($id, $msg);



my $article = RT::Article->new($user);
ok (UNIVERSAL::isa($article, 'RT::Article'));
ok (UNIVERSAL::isa($article, 'RT::Record'));
ok (UNIVERSAL::isa($article, 'RT::Record'));
ok (UNIVERSAL::isa($article, 'DBIx::SearchBuilder::Record') , "It's a searchbuilder record!");


($id, $msg) = $article->Create( Class => $CLASS, Summary => $CLASS, Name => undef);
ok (!$id, $msg);

($id, $msg) = $article->Create( Class => $CLASS, Summary => $CLASS, Name => '');
ok (!$id, $msg);

($id, $msg) = $article->Create( Class => $CLASS, Summary => $CLASS, Name => 'test 1');
ok ($id, $msg);
$article->Load($id);
is ($article->Summary, $CLASS, "The summary is set correct");
my $at = RT::Article->new($RT::SystemUser);
$at->Load($id);
is ($at->id , $id);
is ($at->Summary, $article->Summary);




my  $a1 = RT::Article->new($RT::SystemUser);
 ($id, $msg)  = $a1->Create(Class => $class->id, Name => 'ValidateNameTest'.$$);
ok ($id, $msg);



my  $a2 = RT::Article->new($RT::SystemUser);
($id, $msg)  = $a2->Create(Class => $class->id, Name => 'ValidateNameTest'.$$);
ok (!$id, $msg);

my  $a3 = RT::Article->new($RT::SystemUser);
($id, $msg)  = $a3->Create(Class => $class->id, Name => 'ValidateNameTest2'.$$);
ok ($id, $msg);
($id, $msg) =$a3->SetName('ValidateNameTest'.$$);

ok (!$id, $msg);

($id, $msg) =$a3->SetName('ValidateNametest2'.$$);

ok ($id, $msg);





my $newart = RT::Article->new($RT::SystemUser);
$newart->Create(Name => 'DeleteTest'.$$, Class => '1');
$id = $newart->Id;

ok($id, "New article has an id");


 $article = RT::Article->new($RT::SystemUser);
$article->Load($id);
ok ($article->Id, "Found the article");
my $val;
 ($val, $msg) = $article->Delete();
ok ($val, "Article Deleted: $msg");

 $a2 = RT::Article->new($RT::SystemUser);
$a2->Load($id);
ok ($a2->Disabled, "the article is disabled");



my $class1 = RT::Class->new($RT::SystemUser);
($id, $msg) = $class1->Create(Name => "ScopedClassTest1-$$");
ok ($id, $msg);

my $class2 = RT::Class->new($RT::SystemUser);
($id, $msg) = $class2->Create(Name => "ScopedClassTest2-$$");
ok ($id, $msg);

my $a4 = RT::Article->new($RT::SystemUser);
($id, $msg) = $a4->Create(Class => $class1->id, Name => "ScopedClassTest$$" );
ok ($id, $msg);

my $a5 = RT::Article->new($RT::SystemUser);
($id, $msg) = $a5->Create(Class => $class1->id, Name => "ScopedClassTest$$" );
ok (!$id, $msg);

my $a6 = RT::Article->new($RT::SystemUser);
($id, $msg) = $a6->Create(Class => $class2->id, Name => "ScopedClassTest$$" );
ok ($id, $msg);
is ($a6->ClassObj->Name, $class2->Name, 'Class name is ' . $class2->Name);

# Can't change class if Name is used in destination class
($val, $msg) = $a6->SetClass($class1->id);
ok (!$val, $msg);

($val, $msg) = $a6->SetName('Changed name');
ok ($val, $msg);
($val, $msg) = $a6->SetClass($class1->id);
ok ($val, $msg);

my $a7 = RT::Article->new($RT::SystemUser);
($id, $msg) = $a7->Create(Class => $class1->id, Name => "ScopedClassTest$$-2" );
ok ($id, $msg);
($val, $msg) = $a7->SetName("Changed name");
ok (!$val, $msg);
is ($msg, $a7->loc('Name in use'), 'Name in use message');

diag "Moving an article to a class takes CreateArticle there";

my $limited = RT::Test->load_or_create_user( Name => "ScopedClassUser-$$" );
ok( $limited->Id, 'Created a user with rights on ' . $class1->Name );

my $principal = $limited->PrincipalObj;
ok( $principal->GrantRight( Object => $class1, Right => $_ ), "Granted $_ on " . $class1->Name )
    for qw/ShowArticle CreateArticle ModifyArticle/;

my $a8 = RT::Article->new( RT::CurrentUser->new($limited) );
( $id, $msg ) = $a8->Create( Class => $class1->id, Name => "ScopedClassAcl$$" );
ok( $id, $msg );

( $val, $msg ) = $a8->SetClass( $class2->id );
ok( !$val, $msg );
is( $msg, $a8->loc('Permission Denied'), 'Permission Denied message' );

( $val, $msg ) = $a8->SetClass( $class2->Name );
ok( !$val, $msg );
is( $msg, $a8->loc('Permission Denied'), 'Permission Denied message' );

( $val, $msg ) = $a8->SetClass( $class1->id );
is( $msg, $a8->loc('That is already the current value'), 'No-op class set' );

ok( $principal->GrantRight( Object => $class2, Right => 'CreateArticle' ),
    'Granted CreateArticle on ' . $class2->Name );

( $val, $msg ) = $a8->SetClass( $class2->id );
ok( $val, $msg );

my $a8_reload = RT::Article->new( RT->SystemUser );
$a8_reload->Load( $a8->id );
is( $a8_reload->__Value('Class'), $class2->id, 'Article moved to ' . $class2->Name );


# NOT OK
#$RT::Handle->SimpleQuery("DELETE FROM Links");

my $article_a = RT::Article->new($RT::SystemUser);
($id, $msg) = $article_a->Create( Class => $CLASS, Summary => "ArticleTestlink1".$$, Name => 'test 2');
ok($id,$msg);

my $article_b = RT::Article->new($RT::SystemUser);
($id, $msg) = $article_b->Create( Class => $CLASS, Summary => "ArticleTestlink2".$$, Name => 'test 3');
ok($id,$msg);

# Create a link between two articles
($id, $msg) = $article_a->AddLink( Type => 'RefersTo', Target => $article_b->URI);
ok($id,$msg);

# Make sure that Article Bs "ReferredToBy" links object refers to to this article
my $refers_to_b = $article_b->ReferredToBy;
is($refers_to_b->Count, 1, "Found one thing referring to b");
my $first = $refers_to_b->First;
ok ($first->isa('RT::Link'), "IT's an RT link - ref ".ref($first) );
is($first->TargetObj->Id, $article_b->Id, "Its target is B");

ok($refers_to_b->First->BaseObj->isa('RT::Article'), "Yep. its an article");


# Make sure that Article A's "RefersTo" links object refers to this article"
my $referred_To_by_a = $article_a->RefersTo;
is($referred_To_by_a->Count, 1, "Found one thing referring to b ".$referred_To_by_a->Count. "-".$referred_To_by_a->First->id . " - ".$referred_To_by_a->Last->id);
 $first = $referred_To_by_a->First;
ok ($first->isa('RT::Link'), "IT's an RT link - ref ".ref($first) );
is ($first->TargetObj->Id, $article_b->Id, "Its target is B - " . $first->TargetObj->Id);
is ($first->BaseObj->Id, $article_a->Id, "Its base is A");

ok($referred_To_by_a->First->BaseObj->isa('RT::Article'), "Yep. its an article");

# Delete the link
($id, $msg) = $article_a->DeleteLink(Type => 'RefersTo', Target => $article_b->URI);
ok($id,$msg);


# Create an Article A RefersTo Ticket 1 from the Articles side
use RT::Ticket;


my $tick = RT::Ticket->new($RT::SystemUser);
$tick->Create(Subject => "Article link test ", Queue => 'General');
$tick->Load($tick->Id);
ok ($tick->Id, "Found ticket ".$tick->id);
($id, $msg) = $article_a->AddLink(Type => 'RefersTo', Target => $tick->URI);
ok($id,$msg);

# Find all tickets whhich refer to Article A

use RT::Tickets;
use RT::Links;

my $tix = RT::Tickets->new($RT::SystemUser);
ok ($tix, "Got an RT::Tickets object");
ok ($tix->LimitReferredToBy($article_a->URI)); 
is ($tix->Count, 1, "Found one ticket linked to that article");
is ($tix->First->Id, $tick->id, "It's even the right one");



# Find all articles which refer to Ticket 1
use RT::Articles;

my $articles = RT::Articles->new($RT::SystemUser);
ok($articles->isa('RT::Articles'), "Created an article collection");
ok($articles->isa('RT::SearchBuilder'), "Created an article collection");
ok($articles->isa('DBIx::SearchBuilder'), "Created an article collection");
ok($tick->URI, "The ticket does still have a URI");
$articles->LimitRefersTo($tick->URI);

is($articles->Count(), 1);
is ($articles->First->Id, $article_a->Id);
is ($articles->First->URI, $article_a->URI);



# Find all things which refer to ticket 1 using the RT API.

my $tix2 = RT::Links->new($RT::SystemUser);
ok ($tix2->isa('RT::Links'));
ok($tix2->LimitRefersTo($tick->URI));
is ($tix2->Count, 1);
is ($tix2->First->BaseObj->URI ,$article_a->URI);



# Delete the link from the RT side.
my $t2 = RT::Ticket->new($RT::SystemUser);
$t2->Load($tick->Id);
($id, $msg)= $t2->DeleteLink( Base => $article_a->URI, Type => 'RefersTo');
ok ($id, $msg . " - $id - $msg");

# it is actually deleted
my $tix3 = RT::Links->new($RT::SystemUser);
$tix3->LimitReferredToBy($tick->URI);
is ($tix3->Count, 0);

# Recreate the link from teh RT site
($id, $msg) = $t2->AddLink( Base => $article_a->URI, Type => 'RefersTo');
ok ($id, $msg);

# Find all tickets whhich refer to Article A

# Find all articles which refer to Ticket 1




my $art = RT::Article->new($RT::SystemUser);
($id, $msg) = $art->Create (Class => $CLASS, Name => 'test 4');
ok ($id,$msg);

ok($art->URI);
ok($art->__Value('URI') eq $art->URI, "The uri in the db is set correctly");




 $art = RT::Article->new($RT::SystemUser);
($id, $msg) = $art->Create (Class => $CLASS, Name => 'test 5');
ok ($id,$msg);

ok($art->URIObj);
ok($art->__Value('URI') eq $art->URIObj->URI, "The uri in the db is set correctly");


diag "SetClass must reject empty/undef/0/invalid class values";
{
    my $ecc1 = RT::Class->new( RT->SystemUser );
    ( $id, $msg ) = $ecc1->Create( Name => "EmptyClassTest1-$$" );
    ok( $id, $msg );

    my $ecc2 = RT::Class->new( RT->SystemUser );
    ( $id, $msg ) = $ecc2->Create( Name => "EmptyClassTest2-$$" );
    ok( $id, $msg );

    my $ea = RT::Article->new( RT->SystemUser );
    ( $id, $msg ) = $ea->Create( Class => $ecc1->id, Name => "EmptyClassArticle-$$" );
    ok( $id, $msg );
    is( $ea->Class, $ecc1->id, "Article starts in class " . $ecc1->id );

    # Empty string
    ( $val, $msg ) = $ea->SetClass('');
    ok( !$val, "SetClass('') is rejected: $msg" );
    is( $ea->Class, $ecc1->id, "Class unchanged after SetClass('')" );

    # undef
    ( $val, $msg ) = $ea->SetClass(undef);
    ok( !$val, "SetClass(undef) is rejected: $msg" );
    is( $ea->Class, $ecc1->id, "Class unchanged after SetClass(undef)" );

    # zero
    ( $val, $msg ) = $ea->SetClass(0);
    ok( !$val, "SetClass(0) is rejected: $msg" );
    is( $ea->Class, $ecc1->id, "Class unchanged after SetClass(0)" );

    # non-existent class id
    ( $val, $msg ) = $ea->SetClass( $ecc2->id + 1_000_000 );
    ok( !$val, "SetClass(non-existent id) is rejected: $msg" );
    is( $ea->Class, $ecc1->id, "Class unchanged after SetClass(non-existent id)" );

    # The web/REST update path with an explicit empty Class
    $ea->Update( AttributesRef => ['Class'], ARGSRef => { Class => '' } );
    is( $ea->Class, $ecc1->id, "Class unchanged after Update with empty Class" );

    # Positive control: a valid class id still works
    ( $val, $msg ) = $ea->SetClass( $ecc2->id );
    ok( $val, "SetClass(valid id) succeeds: $msg" );
    is( $ea->Class, $ecc2->id, "Class changed to " . $ecc2->id );

    # Positive control: a class name still resolves to its id
    ( $val, $msg ) = $ea->SetClass( $ecc1->Name );
    ok( $val, "SetClass(class name) succeeds: $msg" );
    is( $ea->Class, $ecc1->id, "Class changed back to " . $ecc1->id . " via name" );
}

my $art_id = $art->id;
$art = RT::Article->new($RT::SystemUser);
$art->Load($art_id);
is ($art->Id, $art_id, "Loaded article 1");
my $s =$art->Summary;
($val, $msg) = $art->SetSummary("testFoo");
ok ($val, $msg);
ok ($art->Summary eq 'testFoo', "The Summary was set to foo");
my $t = $art->Transactions();
my $trans = $t->Last;
ok ($trans->Type eq 'Set', "It's a Set transaction");
ok ($trans->Field eq 'Summary', "it is about setting the Summary");
is  ($trans->NewValue , 'testFoo', "The new content is 'foo'");
is ($trans->OldValue,$s, "the old value was preserved");

diag "Article template code and DisallowExecuteCode";
{
    my $code_cf = RT::CustomField->new( RT->SystemUser );
    ( $val, $msg ) = $code_cf->Create(
        Name       => 'Article Template Content-' . $$,
        LookupType => RT::Article->CustomFieldLookupType,
        Type       => 'Text',
    );
    ok( $val, $msg );
    ( $val, $msg ) = $code_cf->AddToObject($class);
    ok( $val, $msg );

    my $cf_arg = 'CustomField-' . $code_cf->Id;
    my $code   = 'value: {2 + 3}';

    is( RT::Article->ContentHasTemplateCode($code), 1, 'content with a code block is code' );
    is( RT::Article->ContentHasTemplateCode('value: 5'), 0, 'plain content is not code' );
    is( RT::Article->ContentHasTemplateCode('an unbalanced { brace'), 1, 'an unbalanced open brace is code' );
    is( RT::Article->ContentHasTemplateCode('an unbalanced } brace'), 1, 'an unbalanced close brace is code' );

    # The HTML editor and the HTML scrubber encode the code in HTML CFs, and
    # ParseTemplate decodes it again before running it
    is( RT::Article->ContentHasTemplateCode('<p>id: {$Ticket-&gt;Id}</p>'),
        1, 'HTML encoded code is code' );

    # Escaped braces leave nothing for Text::Template to run
    is( RT::Article->ContentHasTemplateCode('id: &#123;$Ticket-&gt;Id&#125;'),
        0, 'content with no unescaped braces is not code' );

    RT->Config->Set( EnableArticleTemplates => 1 );

    my $allowed = RT::Article->new($user);
    ( $val, $msg ) = $allowed->Create(
        Class   => $CLASS,
        Name    => 'code allowed ' . $$,
        $cf_arg => $code,
    );
    ok( $val, $msg );
    is( $allowed->FirstCustomFieldValue( $code_cf->Id ),
        $code, 'code stored when DisallowExecuteCode is not set' );
    is( ( $allowed->ParseTemplate($code) )[0], 'value: 5', 'stored code is run as a template' );

    RT->Config->Set( DisallowExecuteCode => 1 );

    my $rejected = RT::Article->new($user);
    ( $val, $msg ) = $rejected->Create(
        Class   => $CLASS,
        Name    => 'code rejected ' . $$,
        $cf_arg => $code,
    );
    ok( !$val, "Create with code is rejected: $msg" );

    my $denied = RT::Article->new($user);
    ( $val, $msg ) = $denied->Create(
        Class   => $CLASS,
        Name    => 'code denied ' . $$,
        $cf_arg => 'value: 5',
    );
    ok( $val, "Create without code still succeeds: $msg" );

    ( $val, $msg ) = $denied->AddCustomFieldValue( Field => $code_cf->Id, Value => $code );
    ok( !$val, "AddCustomFieldValue with code is rejected: $msg" );
    is( $denied->FirstCustomFieldValue( $code_cf->Id ),
        'value: 5', 'the stored value is unchanged' );

    ( $val, $msg ) = $denied->AddCustomFieldValue( Field => $code_cf->Id, Value => 'value: 6' );
    ok( $val, "AddCustomFieldValue without code still succeeds: $msg" );
    is( $denied->FirstCustomFieldValue( $code_cf->Id ), 'value: 6', 'the new value is stored' );

    my $multi_cf = RT::CustomField->new( RT->SystemUser );
    ( $val, $msg ) = $multi_cf->Create(
        Name       => 'Article Template Multiple-' . $$,
        LookupType => RT::Article->CustomFieldLookupType,
        Type       => 'FreeformMultiple',
    );
    ok( $val, $msg );
    ( $val, $msg ) = $multi_cf->AddToObject($class);
    ok( $val, $msg );

    ( $val, $msg ) = $denied->AddCustomFieldValue( Field => $multi_cf->Id, Value => 'value: {2 + q(' );
    ok( !$val, "AddCustomFieldValue with the start of a code block is rejected: $msg" );
    ( $val, $msg ) = $denied->AddCustomFieldValue( Field => $multi_cf->Id, Value => ') + 3}' );
    ok( !$val, "AddCustomFieldValue with the end of a code block is rejected: $msg" );
    is( $denied->CustomFieldValues( $multi_cf->Id )->Count, 0, 'no values are stored' );

    # With the feature off nothing parses article content, so braces are just text
    RT->Config->Set( EnableArticleTemplates => 0 );

    ( $val, $msg ) = $denied->AddCustomFieldValue( Field => $code_cf->Id, Value => $code );
    ok( $val, "code is stored when article templates are disabled: $msg" );
    is( $denied->FirstCustomFieldValue( $code_cf->Id ), $code, 'the code content is stored' );

    RT->Config->Set( DisallowExecuteCode => 0 );
}

done_testing();
