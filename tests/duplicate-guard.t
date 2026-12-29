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
    ['saveList','selectFirst'],
    ['searchItemForPanel','searchItem'],
) {
    my ($start,$end) = @$pair;
    my ($body) = $source =~ /(    sub \Q$start\E\s*\{.*?)(?=\n    sub \Q$end\E\s*\{)/s;
    die "Missing methods: $start to $end" unless $body;
    push @methods,$body;
}
# Exercise the real search entry point and preflight; replace only the
# external-provider portion with a local counter and optional result.
my ($searchPrefix)=$source =~ /(    sub searchItem\s*\{.*?)(?=\n        # GCJav: one provider only\.)/s;
die 'Missing search preflight' unless $searchPrefix;
push @methods, $searchPrefix . q~
        $self->{providerRequests}++;
        if ($self->{fixtureResult}) {
            $self->{acceptedResult} = $self->_gcjavConfirmDuplicate(
                {title=>$self->{fixtureResult}},1,0);
        }
    }
~;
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
    sub updateSelectedItemInfoFromPanel {
        my ($self)=@_;
        my $row=$self->{itemArray}->[$self->{currentItem}];
        return unless $row;
        my $data=$self->{panel}->{data};
        my $changed=0;
        for my $field (qw(title notes)) {
            next unless defined $data->{$field};
            if (!defined($row->{$field}) || $row->{$field} ne $data->{$field}) {
                $row->{$field}=$data->{$field};
                $changed=1;
            }
        }
        $self->{parent}->markAsUpdated if $changed;
    }
    sub save {
        my ($self)=@_;
        $self->updateSelectedItemInfoFromPanel;
        return (0,'fixture failure') if $self->{failSave};
        $self->{parent}->removeUpdatedMark;
        return (1,undef);
    }
}
{
    package FixtureView;
    sub getCurrentItems { $_[0]->{selected} }
}
{
    package FixturePanel;
    sub getAsHash { die "cannot read panel" if $_[0]->{fail}; $_[0]->{data} }
    sub isReadOnly { 0 }
    sub getValue { $_[0]->{data}->{$_[1]} }
    sub title {
        my ($self,$value)=@_;
        $self->{data}->{title}=$value if @_ > 1;
        return $self->{data}->{title};
    }
}
{
    package FixtureWidget;
    sub setChanged { $_[0]->{changed}++ }
}
{
    package FixtureModel;
    sub getDefaultValues { {title=>'New Movie',notes=>'',tags=>[]} }
    sub getSearchFields { ['title'] }
}
{
    package FixturePreferences;
    sub plugin { 'gcjav' }
}
{
    package FixtureOptions;
    sub file { 'fixture.gcs' }
}
{
    package Gtk3::MessageDialog;
    sub new { bless {},shift }
    sub set_position {}
    sub run {}
    sub destroy {}
}
{
    package GCUtils;
    sub formatOpenSaveError { 'fixture save failed' }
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
        model=>bless({commonFields=>{id=>'id',title=>'title'},fieldsNotFormatted=>[],preferences=>bless({},'FixturePreferences')},'FixtureModel'),
        items=>bless({itemArray=>[
            {id=>1,title=>'TEST-001',notes=>'keep original'},
            {id=>2,title=>'TEST-002',notes=>'keep second'},
        ],currentItem=>1,removed=>0},'FixtureItems'),
        itemsView=>bless({selected=>[1]},'FixtureView'),
        panel=>bless({data=>{},title=>bless({},'FixtureWidget')},'FixturePanel'),
        options=>bless({},'FixtureOptions'),
        lang=>{},
        menubar=>bless({},'FixtureControl'),
        toolbar=>bless({},'FixtureControl'),
        saveIsNeeded=>$dirty||0,
        windowTitle=>'Fixture',
        canSwitch=>1,
    },'DuplicateFixture';
    $f->{items}->{panel}=$f->{panel};
    $f->{items}->{parent}=$f;
    Scalar::Util::weaken($f->{items}->{parent});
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
sub saved_frame {
    my $f=frame();
    $f->{panel}->{data}->{title}='TEST-003';
    $f->{panel}->{data}->{notes}='saved manual data';
    die 'fixture save failed' unless $f->saveList;
    return $f;
}
sub lookup {
    my ($f,$query,$sync,$plugin)=@_;
    $f->{panel}->{data}->{title}=$query;
    $f->{items}->updateSelectedItemInfoFromPanel if $sync;
    $f->searchItemForPanel($f->{panel},$plugin||'gcjav');
}
subtest 'saved form cancellation restores code before and after automatic synchronization' => sub {
    for my $sync (0,1) {
        my $f=saved_frame();
        $f->{panel}->{data}->{notes}='new unsaved notes';
        lookup($f,'test 001',$sync);
        is($dialogs,1,'one duplicate dialog');
        is($f->{providerRequests}||0,0,'duplicate rejected before fetching');
        is(count_rows($f),3,'no record removed or added');
        is(last_row($f)->{title},'TEST-003','saved code restored in list');
        is($f->{panel}->{data}->{title},'TEST-003','saved code restored in entry');
        is(last_row($f)->{notes},'new unsaved notes','new manual edit retained');
        is($f->{items}->{itemArray}->[0]->{title},'TEST-001','original duplicate untouched');
        is($f->{items}->{itemArray}->[0]->{notes},'keep original','original data untouched');
        ok($f->{saveIsNeeded},'other unsaved changes stay dirty');
    }
};
subtest 'view existing restores saved code before selection and preserves manual information' => sub {
    my $f=saved_frame();
    $answer=1;
    lookup($f,'TEST-001',1);
    is(last_row($f)->{title},'TEST-003','saved form restored');
    is(last_row($f)->{notes},'saved manual data','manual information retained');
    is($f->{items}->{selected},0,'existing record selected');
    is(count_rows($f),3,'all records retained');
    is($f->{providerRequests}||0,0,'no lookup');
};
subtest 'explicit approval allows one lookup, different results require fresh confirmation' => sub {
    my $f=saved_frame();
    $answer=2;
    $f->{fixtureResult}='TEST-001';
    lookup($f,'TEST-001',1);
    is($dialogs,1,'same result approved only once');
    is($f->{providerRequests},1,'one lookup made');
    ok($f->{acceptedResult},'explicitly approved duplicate accepted');
    is(last_row($f)->{title},'TEST-001','no rollback after approval');
    $f=saved_frame();
    $f->{fixtureResult}='TEST-002';
    $during_dialog=sub { $answer=$dialogs==1?2:0 };
    lookup($f,'TEST-001',1);
    is($dialogs,2,'different provider result prompted again');
    ok(!$f->{acceptedResult},'different duplicate rejected');
    is(last_row($f)->{title},'TEST-003','original code recovered on second rejection');
};
subtest 'new save refreshes baseline; failed save does not' => sub {
    my $f=saved_frame();
    $f->{panel}->{data}->{title}='TEST-004';
    ok($f->saveList,'subsequent successful save');
    lookup($f,'TEST-001',1);
    is(last_row($f)->{title},'TEST-004','last successfully saved title restored');
    $f=saved_frame();
    $f->{panel}->{data}->{title}='TEST-004';
    $f->{items}->{failSave}=1;
    ok(!$f->saveList,'failed save rejected');
    lookup($f,'TEST-001',1);
    is(last_row($f)->{title},'TEST-003','failed save did not replace baseline');
};
subtest 'changes during the dialog are not overwritten by a stale rollback' => sub {
    my $f=saved_frame();
    $during_dialog=sub {
        $f->{panel}->{data}->{title}='TEST-004';
        $f->{items}->updateSelectedItemInfoFromPanel;
    };
    lookup($f,'TEST-001',1);
    is(last_row($f)->{title},'TEST-004','later title retained');
    is(count_rows($f),3,'no record removed');
    $f=saved_frame();
    $during_dialog=sub { $f->newItem(undef,1) };
    lookup($f,'TEST-001',1);
    is(last_row($f)->{title},'New Movie','new selection untouched');
    is(count_rows($f),4,'all rows remain');
    $f=saved_frame();
    $during_dialog=sub { $f->saveList };
    lookup($f,'TEST-001',1);
    is(last_row($f)->{title},'TEST-001','newer successful save is authoritative');
};
subtest 'row identity, panel identity, selection and collection switch protect against stale recovery' => sub {
    my $f=saved_frame();
    my $old=last_row($f);
    $f->{items}->{itemArray}->[-1]=Storable::dclone($old);
    lookup($f,'TEST-001',1);
    is(last_row($f)->{title},'TEST-001','different row with reused ID not restored');
    $f=saved_frame();
    $f->{itemsView}->{selected}=[1,2];
    lookup($f,'TEST-001',1);
    is(last_row($f)->{title},'TEST-001','ambiguous selection is not restored');
    $f=saved_frame();
    $f->{panel}=bless({data=>Storable::dclone($f->{panel}->{data})},'FixturePanel');
    lookup($f,'TEST-001',0);
    is($f->{panel}->{data}->{title},'TEST-001','auxiliary panel not restored');
    $f=saved_frame();
    $f->newList(undef,1,0);
    ok(!exists($f->{gcjavSavedCodes}),'changing collection clears baseline');
};
subtest 'ordinary lookups and preexisting intentional duplicate codes remain unchanged' => sub {
    my $f=saved_frame();
    lookup($f,'TEST-004',1);
    is($dialogs,0,'distinct code not rejected');
    is($f->{providerRequests},1,'normal lookup proceeds');
    $f=saved_frame();
    lookup($f,'TEST-003',1);
    is($dialogs,0,'own code not a duplicate');
    is($f->{providerRequests},1,'refresh proceeds');
    $f=saved_frame();
    $f->{panel}->{data}->{title}='TEST-001';
    ok($f->saveList,'already existing duplicate saved intentionally');
    lookup($f,'TEST-001',1);
    is(last_row($f)->{title},'TEST-001','already saved duplicate not altered');
    is(count_rows($f),3,'intentional duplicate not deleted');
};
subtest 'successful file open captures baseline and saved searches are scoped to main panel' => sub {
    my ($open)=$source =~ /(    sub openFile\s*\{.*?)(?=\n    sub \w+\s*\{)/s;
    like($open||'',qr/if \(\$success\).*?\$self->selectFirst;\s*\$self->_gcjavRememberSavedCodes/s,'baseline captured after successful load');
    like($open||'',qr/delete \$self->\{gcjavSavedCodes\};/,'old collection baseline cleared');
    my ($search)=$source =~ /(    sub searchItemForPanel\s*\{.*?)(?=\n    sub searchItem\s*\{)/s;
    like($search||'',qr/local \$self->\{gcjavSavedSearch\}.*?_gcjavSavedSearchContext/s,'context limited to panel search');
};
done_testing;
