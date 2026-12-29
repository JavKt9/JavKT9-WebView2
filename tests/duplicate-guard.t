use strict;
use warnings;
use Test::More;
use FindBin;
use Scalar::Util ();
use Storable ();

# Test the actual window methods with in-memory GTK and collection fixtures.
# No real collection, network operation or graphical dialog is used.
open my $fh, '<:raw', "$FindBin::Bin/../app/lib/gcstar/GCMainWindow.pm" or die $!;
my $source = do { local $/; <$fh> };
close $fh;
my @methods;
for my $pair (
    ['_gcjavNormalizedMovieCode','addItem'],
    ['newItem','selectAll'],
    ['markAsUpdated','refreshFilters'],
    ['newList','_gcjavBackupDir'],
) {
    my ($start,$end) = @$pair;
    my ($body) = $source =~ /(    sub \Q$start\E\s*\{.*?)(?=\n    sub \Q$end\E\s*\{)/s;
    die "Missing methods: $start to $end" unless $body;
    push @methods,$body;
}
eval 'package DuplicateFixture; '.join("\n",@methods)."\n1;" or die $@;

our ($answer,$dialogs,$during_dialog,$buttons) = (0,0,undef,undef);
{
    package Gtk3::Dialog;
    sub new { $main::dialogs++; $main::buttons=[@_[4..$#_]]; bless {},shift }
    sub get_content_area { $_[0] }
    sub pack_start {}
    sub set_default_response {}
    sub show_all {}
    sub set_titlebar {}
    sub run { $main::during_dialog->() if $main::during_dialog; $main::answer }
    sub destroy {}
}
{
    package Gtk3::HeaderBar;
    sub new { bless {},shift }
    sub set_show_close_button {}
    sub set_has_subtitle {}
    sub set_name {}
    sub set_title {}
}
{
    package Gtk3::Label;
    sub new { bless {},shift }
}
{
    package FixtureItems;
    sub removeCurrentItems {
        my ($self)=@_;
        splice @{$self->{itemArray}},$self->{currentItem},1;
        $self->{currentItem}=0;
        $self->{removed}++;
    }
    sub select { $_[0]->{selected}=$_[1] }
    sub clearList { $_[0]->{itemArray}=[] }
}
{
    package FixtureView;
    sub getCurrentItems { $_[0]->{selected} }
}
{
    package FixturePanel;
    sub getAsHash { die "cannot read panel" if $_[0]->{fail}; $_[0]->{data} }
    sub isReadOnly { 0 }
}
{
    package FixtureModel;
    sub getDefaultValues { {title=>'New Movie',notes=>'',tags=>[]} }
}
{
    package FixtureControl;
    sub setCollectionLock {}
    sub setSaveActive {}
    sub setAddBookmarkActive {}
}
{
    package DuplicateFixture;
    sub addItem {
        my ($f,$info)=@_;
        return if $f->{failNew};
        my $rows=$f->{items}->{itemArray};
        my $row={%$info,id=>scalar(@$rows)+1};
        push @$rows,$row;
        $f->{items}->{currentItem}=$#$rows;
        $f->{itemsView}->{selected}=[$#$rows];
        $f->{panel}->{data}=Storable::dclone($row);
        $f->markAsUpdated;
    }
    sub setNbItems {}
    sub _gcjavSetWindowTitle {}
    sub checkAndSave { $_[0]->{canSwitch} }
    sub reloadDone {}
    sub setFile {}
    sub refreshTitle {}
}
sub frame {
    my ($dirty)=@_;
    $dialogs=0;
    $answer=0;
    $during_dialog=undef;
    my $f=bless {
        model=>bless({commonFields=>{id=>'id',title=>'title'},fieldsNotFormatted=>[]},'FixtureModel'),
        items=>bless({itemArray=>[
            {id=>1,title=>'TEST-001',notes=>'keep original'},
            {id=>2,title=>'TEST-002',notes=>'keep second'},
        ],currentItem=>1,removed=>0},'FixtureItems'),
        itemsView=>bless({selected=>[1]},'FixtureView'),
        panel=>bless({data=>{}},'FixturePanel'),
        menubar=>bless({},'FixtureControl'),
        toolbar=>bless({},'FixtureControl'),
        saveIsNeeded=>$dirty||0,
        windowTitle=>'Fixture',
        canSwitch=>1,
    },'DuplicateFixture';
    $f->newItem(undef,1);
    return $f;
}
sub count_rows { scalar @{$_[0]->{items}->{itemArray}} }
sub last_row { $_[0]->{items}->{itemArray}->[-1] }
sub confirm {
    my ($f,$preflight,$title,$exclude)=@_;
    return $f->_gcjavConfirmDuplicate({title=>$title||'test 001'},defined($exclude)?$exclude:1,$preflight);
}

subtest 'normalization, distinct codes and current-item exclusion' => sub {
    is(DuplicateFixture::_gcjavNormalizedMovieCode('TEST-001'),
        DuplicateFixture::_gcjavNormalizedMovieCode('test 001'),'normalization unchanged');
    my $f=frame();
    ok(confirm($f,1,'TEST-003'),'different code accepted');
    ok(confirm($f,0,'New Movie'),'current item not its own duplicate');
    is($dialogs,0,'no dialog');
};
subtest 'cancel or view existing removes only a genuinely blank provisional row' => sub {
    for my $choice (0,1) {
        my $f=frame();
        $answer=$choice;
        $f->{panel}->{data}->{title}='test 001';
        last_row($f)->{title}='TEST-001';
        ok(!confirm($f,1),'duplicate refused');
        is_deeply($buttons,['Ver existente',1,'Agregar de todas formas',2,'Cancelar',0],'same dialog choices');
        is(count_rows($f),2,'only provisional row removed');
        is($f->{items}->{itemArray}->[0]->{notes},'keep original','original preserved');
        ok(!$f->{saveIsNeeded},'clean state restored');
        ok(!exists($f->{gcjavPendingNewId}),'pending state cleared');
        is($f->{items}->{selected},0,'existing item selected') if $choice==1;
    }
};
subtest 'approval is consumed once for the current row and code' => sub {
    my $f=frame();
    $answer=2;
    ok(confirm($f,1),'approved before fetch');
    ok(confirm($f,0,'TEST-001'),'same approved result accepted');
    is($dialogs,1,'no repeated prompt');
    $answer=0;
    ok(!confirm($f,0),'later attempt prompts again');
    is($dialogs,2,'approval consumed');
    $f=frame();
    $answer=2;
    ok(confirm($f,1),'approval recorded');
    $answer=0;
    ok(!confirm($f,0,'TEST-002'),'different duplicate requires approval');
    is($dialogs,2,'different code prompted');
    $f=frame();
    $answer=2;
    ok(confirm($f,1),'approval recorded');
    $answer=0;
    ok(!confirm($f,0,'TEST-001',0),'new import cannot inherit approval');
    is($dialogs,2,'new import prompted');
    is(count_rows($f),3,'new import did not delete unrelated row');
};
subtest 'successful save and later edits can never remove saved manual row' => sub {
    my $f=frame();
    last_row($f)->{title}='TEST-003';
    last_row($f)->{notes}='saved manual data';
    $f->removeUpdatedMark;
    ok(!exists($f->{gcjavPendingNewId}),'save clears pending identity');
    ok(!confirm($f,0),'duplicate refused');
    is(count_rows($f),3,'saved row retained');
    $f->markAsUpdated;
    ok(!confirm($f,0),'duplicate refused after later edit');
    is(count_rows($f),3,'saved row still retained');
    is(last_row($f)->{notes},'saved manual data','manual data intact');
};
subtest 'stale ID, clean state and replaced identities cannot authorize deletion' => sub {
    my $f=frame();
    $f->{saveIsNeeded}=0;
    ok(!confirm($f,0),'clean state refused');
    is(count_rows($f),3,'clean row retained even with stale marker');
    $f=frame();
    $answer=2;
    ok(confirm($f,1),'approval recorded');
    my $old=last_row($f);
    $f->{items}->{itemArray}->[-1]=Storable::dclone($old);
    $answer=0;
    ok(!confirm($f,0),'same ID but different row refused');
    is($dialogs,2,'replacement cannot inherit approval');
    is(count_rows($f),3,'replacement preserved');
    ok(!$f->{items}->{removed},'no unsafe deletion');
};
subtest 'manual fields and unrelated titles are preserved on cancel and view' => sub {
    for my $change ('panel','row','title','paneltitle','nested') {
        for my $choice (0,1) {
            my $f=frame();
            if ($change eq 'panel') { $f->{panel}->{data}->{notes}='unsaved'; }
            elsif ($change eq 'row') { last_row($f)->{notes}='unsaved'; }
            elsif ($change eq 'title') { last_row($f)->{title}='TEST-003'; }
            elsif ($change eq 'paneltitle') { $f->{panel}->{data}->{title}='TEST-003'; }
            else { push @{last_row($f)->{tags}},'custom'; }
            $answer=$choice;
            ok(!confirm($f,1),"$change choice $choice refuses duplicate");
            is(count_rows($f),3,'edited row retained');
            ok($f->{saveIsNeeded},'dirty state retained');
            ok(!exists($f->{gcjavPendingNewId}),'cleanup disarmed');
        }
    }
};
subtest 'ambiguous selection, failed snapshots and failed creation fail safe' => sub {
    my $f=frame();
    $f->{itemsView}->{selected}=[1,2];
    ok(!confirm($f,1),'multiple selection');
    is(count_rows($f),3,'all records retained');
    $f=frame();
    push @{$f->{items}->{itemArray}},{id=>4,title=>'TEST-004'};
    ok(!confirm($f,1),'provisional row no longer last');
    is(count_rows($f),4,'all records retained');
    $f=frame();
    $f->{panel}->{fail}=1;
    ok(!confirm($f,1),'panel unavailable');
    is(count_rows($f),3,'all records retained');
    $f=frame();
    $f->{failNew}=1;
    $f->newItem(undef,1);
    ok(!exists($f->{gcjavPendingNewId}),'failed creation does not tag previous row');
    ok(!confirm($f,1),'duplicate refused');
    is(count_rows($f),3,'previous row retained');
};
subtest 'preexisting and later changes never lose the dirty indicator' => sub {
    my $f=frame(1);
    ok(!confirm($f,1),'duplicate refused');
    is(count_rows($f),2,'safe placeholder removed');
    ok($f->{saveIsNeeded},'prior edits still dirty');
    $f=frame();
    $f->{items}->{itemArray}->[1]->{notes}='modified';
    $f->markAsUpdated;
    ok(!confirm($f,1),'duplicate refused');
    is(count_rows($f),2,'safe placeholder removed');
    ok($f->{saveIsNeeded},'later changes still dirty');
    is($f->{items}->{itemArray}->[1]->{notes},'modified','other edit preserved');
};
subtest 'collection switch and changing selection during a prompt' => sub {
    my $f=frame();
    $f->{canSwitch}=0;
    $f->newList(undef,1,0);
    ok(exists($f->{gcjavPendingNewId}),'cancelled switch retains pending state');
    $f->{canSwitch}=1;
    $f->newList(undef,1,0);
    ok(!exists($f->{gcjavPendingNewId}),'accepted switch clears marker');
    is(count_rows($f),0,'fixture collection cleared');
    $f=frame();
    $during_dialog=sub { $f->newItem(undef,1) };
    ok(!confirm($f,1),'cancel old prompt');
    is(count_rows($f),4,'new row and old row preserved');
    is($f->{gcjavPendingNewId},4,'new pending identity undisturbed');
    $during_dialog=undef;
};
subtest 'integration retains existing search and import flow' => sub {
    my ($search)=$source =~ /(    sub searchItem\s*\{.*?)(?=\n    sub \w+\s*\{)/s;
    like($search||'',qr/_gcjavPendingDuplicateRow.*?_gcjavConfirmDuplicate\(\{\$titleField => \$query\}, 1, 1\)/s,'guard before existing search');
    my ($open)=$source =~ /(    sub openFile\s*\{.*?)(?=\n    sub \w+\s*\{)/s;
    like($open||'',qr/_gcjavClearPendingDuplicate;.*?initProgress/s,'opening collection invalidates pending state');
    my ($add)=$source =~ /(    sub addItem\s*\{.*?)(?=\n    sub downloadPicture\s*\{)/s;
    like($add||'',qr/showCurrent;\s*\$self->_gcjavClearPendingDuplicate/s,'successful metadata application invalidates state');
    like($source,qr/use Scalar::Util \(\);/,'identity helper loaded');
};
done_testing;
