use strict;
use warnings;
use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use lib "$FindBin::Bin/../app/lib/gcstar";
use GCJavDuplicateHints ();
use MIME::Base64 qw(decode_base64);

# Load introspection during compilation so its INIT blocks can run.
# Keep the ordinary suite usable on machines without Gtk3 or a display.
BEGIN {
    if (@ARGV && $ARGV[0] eq '--gtk') {
        require Gtk3;
        Gtk3->import();
    }
}

my $dir=tempdir(CLEANUP=>1);
my $cover="$dir/CODE-123_0";
sub put_file {
    my ($file,$content)=@_;
    open my $fh,'>:raw',$file or die $!;
    print {$fh} $content;
    close $fh or die $!;
}
put_file($cover,decode_base64('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='));
my $ctl=bless {},'GCJavDuplicateHints';
if (@ARGV && $ARGV[0] eq '--gtk') {
    Gtk3->init;
    my ($store,$completion)=GCJavDuplicateHints::_rich_layout();
    my $entry=Gtk3::Entry->new;
    $entry->set_completion($completion);
    ok(!$completion->get_popup_set_width,'popup uses content width');
    my $iter=$store->append;
    my $pix=$ctl->_thumbnail($cover);
    ok($pix,'GTK decodes an extensionless local PNG');
    die 'PNG not loaded' unless $pix;
    $store->set($iter,0,'CODE-123',1,0,2,$pix,3,'CODE-123',4,'dialog-warning',5,'Ya existe');
    my ($text)=$store->get($iter,3);
    is($text,'CODE-123','native GTK completion accepts rich row');
    my ($image)=$store->get($iter,2);
    ok($image && $image->get_height <= 58 && $image->get_width <= 64,'thumbnail fits row');
    $entry->destroy;
    done_testing;
    exit;
}
our (@timers,@idle,$loads);
$loads=0;
# Install the fixtures only for the headless tests.
{
    no warnings 'once';
    *Glib::Timeout::add=sub { push @timers,$_[2] };
    *Glib::Idle::add=sub { push @idle,$_[1] };
    *Gtk3::Gdk::Pixbuf::new_from_file_at_scale=sub {
        $loads++;
        die "bad image" if $_[1] =~ /broken$/;
        return bless {path=>$_[1],w=>$_[2],h=>$_[3],aspect=>$_[4]},'MockImage';
    };
}
{
    package HintEntry;
    sub has_focus { 1 }
    sub get_text { $_[0]->{text} }
    sub set_icon_from_icon_name {}
    sub set_icon_tooltip_text {}
    package HintOptions;
    sub file { $_[0]->{file} }
    package HintWindow;
    sub _gcjavCurrentSavedSearchRow { $_[0]->{items}->{itemArray}->[0] }
    package HintModel;
    sub clear { $_[0]->{rows}=[] }
    sub append { push @{$_[0]->{rows}},[]; $#{$_[0]->{rows}} }
    sub set {
        my ($s,$i,@a)=@_;
        while (@a) {my ($col,$v)=splice(@a,0,2);$s->{rows}[$i][$col]=$v}
    }
}
sub fixture {
    @timers=(); @idle=();
    my $panel={};
    my $win=bless {panel=>$panel, options=>bless({file=>"$dir/test.gcs"},'HintOptions'),
        model=>{commonFields=>{title=>'title',id=>'id',cover=>'picture'}},
        items=>{itemArray=>[{id=>1,title=>'Editing'},{id=>2,title=>'CODE-123',picture=>'CODE-123_0'},
            {id=>3,title=>'CODE-1234',picture=>'missing'}]}},'HintWindow';
    return bless {window=>$win,panel=>$panel,model=>bless({},'HintModel'),
        rich=>1,entry=>bless({text=>'CODE123'},'HintEntry'),generation=>0},'GCJavDuplicateHints';
}
subtest 'local paths and catalog-relative filenames' => sub {
    is(GCJavDuplicateHints::_cover_path('C:/Test/List.gcs','.List_pictures/CODE_0'),'C:/Test/.List_pictures/CODE_0','managed relative filename');
    is(GCJavDuplicateHints::_cover_path('C:/Test/List.gcs','D:\\Pics\\Cover.png'),'D:/Pics/Cover.png','absolute filename');
    for my $bad ('https://example.com/a','file:///C:/a','//server/share','\\\\server\\share','C:relative','',[]) {
        ok(!scalar GCJavDuplicateHints::_cover_path('C:/Test/List.gcs',$bad),'invalid or remote path skipped');
    }
};
subtest 'extensionless images, limited cache and missing files' => sub {
    my $pix=$ctl->_thumbnail($cover);
    is_deeply([@{$pix}{qw(w h aspect)}],[64,58,1],'preserve aspect ratio');
    is($ctl->_thumbnail($cover),$pix,'cache hit');
    is($loads,1,'single decode');
    ok(!$ctl->_thumbnail("$dir/missing"),'missing image skipped');
    put_file("$dir/not-image",'not an image');
    ok(!$ctl->_thumbnail("$dir/not-image"),'nonimage skipped');
    put_file("$dir/broken","\x89PNG\r\n\x1a\ninvalid");
    ok(!$ctl->_thumbnail("$dir/broken"),'decoder exception contained');
    for my $i (1..55) {put_file("$dir/p$i",'GIF89a');$ctl->_thumbnail("$dir/p$i")}
    is(scalar keys %{$ctl->{cache}},48,'cache bounded');
};
subtest 'warning and viewing actions stay distinct; work runs after typing' => sub {
    my $s=fixture();
    my $before=$loads;
    $s->refresh;
    my $rows=$s->{model}{rows};
    is($rows->[0][3],'CODE-123','exact code first');
    is($rows->[0][4],'dialog-warning','warning icon');
    like($rows->[0][5],qr/Ya existe/,'warning text');
    is($rows->[1][4],'edit-find','search icon');
    is($rows->[1][5],'Ver ficha existente','partial action');
    is($loads,$before,'typing performs no image decoding');
    $timers[0]->();
    ok($idle[0]->(),'one cover at a time');
    ok($rows->[0][2],'thumbnail loaded');
    ok(!$idle[0]->(),'last row ends processing');
    ok(!$rows->[1][2],'missing cover leaves plain row');
};
subtest 'old timer and old idle callbacks cannot paint new results' => sub {
    my $s=fixture();
    $s->refresh;
    $s->refresh;
    $timers[0]->();
    is(scalar @idle,0,'superseded timeout ignored');
    $timers[1]->();
    $s->clear;
    ok(!$idle[0]->(),'superseded idle ignored');
    is_deeply($s->{model}{rows},[],'no stale row');
};
subtest 'replaced row does not inherit stale art' => sub {
    my $s=fixture();
    $s->refresh;
    $s->{window}{items}{itemArray}[1]={id=>2,title=>'CODE-123',picture=>'CODE-123_0'};
    $timers[0]->();
    $idle[0]->();
    ok(!$s->{model}{rows}[0][2],'row identity rechecked');
};
done_testing;
