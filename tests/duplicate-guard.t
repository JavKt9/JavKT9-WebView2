use strict;
use warnings;
use Test::More;
use FindBin;
use Scalar::Util ();
use Storable ();
use lib "$FindBin::Bin/../app/lib/gcstar";
use GCJavDuplicateHints ();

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
    sub pack_start { push @{$_[0]->{cells}}, $_[1] }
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
    sub viewAllItems { $_[0]->{showAll}++; $_[0]->{filterSearch}->{hidden}=0 }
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
    $f->{panel}->{parent}=$f;
    Scalar::Util::weaken($f->{panel}->{parent});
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
# Minimal GTK completion fixtures. The real controller attaches signal
# handlers, populates a local model, and queues navigation on the idle loop.
our @idle;
{
    package Gtk3::Entry;
    sub new { bless {focus=>1,text=>'',signals=>{}},shift }
    sub signal_connect { $_[0]->{signals}->{$_[1]}=$_[2] }
    sub set_completion { $_[0]->{completion}=$_[1] }
    sub has_focus { $_[0]->{focus} }
    sub get_text { $_[0]->{text} }
    sub set_icon_from_icon_name { $_[0]->{icon}=$_[2] }
    sub set_icon_tooltip_text { $_[0]->{tooltip}=$_[2] }
    sub type {
        my ($self,$text)=@_;
        $self->{text}=$text;
        $self->{panel}->{data}->{title}=$text;
        $self->{signals}->{changed}->($self);
    }
}
{
    package Gtk3::ListStore;
    sub new { bless {rows=>[]},shift }
    sub clear { $_[0]->{rows}=[] }
    sub append { push @{$_[0]->{rows}},[]; $#{$_[0]->{rows}} }
    sub set {
        my ($self,$iter,@args)=@_;
        while (@args) { my ($col,$val)=splice(@args,0,2); $self->{rows}->[$iter]->[$col]=$val }
    }
    sub get { $_[0]->{rows}->[$_[1]]->[$_[2]] }
}
{
    package Gtk3::EntryCompletion;
    sub new { bless {signals=>{}},shift }
    sub set_model { $_[0]->{model}=$_[1] }
    sub set_text_column { $_[0]->{text_column}=$_[1] }
    sub set_match_func { $_[0]->{match_func}=$_[1] }
    sub set_minimum_key_length { $_[0]->{minimum}=$_[1] }
    sub set_inline_completion { $_[0]->{inline_completion}=$_[1] }
    sub set_inline_selection { $_[0]->{inline_selection}=$_[1] }
    sub set_popup_set_width { $_[0]->{wide}=$_[1] }
    sub set_popup_single_match { $_[0]->{single}=$_[1] }
    sub set_popup_completion { $_[0]->{popup}=$_[1] }
    sub signal_connect { $_[0]->{signals}->{$_[1]}=$_[2] }
    sub pick {
        my ($self,$index)=@_;
        return $self->{signals}->{'match-selected'}->($self,$self->{model},$index);
    }
}
{
    package Glib::Idle;
    sub add { push @main::idle,$_[1] }
}
{
    package FixtureFilter;
    sub test { !$_[0]->{hidden} }
}
sub attach_hints {
    my ($f)=@_;
    @idle=();
    my $entry=Gtk3::Entry->new;
    $entry->{panel}=$f->{panel};
    my $hints=GCJavDuplicateHints->attach($entry,$f->{panel});
    return ($entry,$hints);
}
sub run_idle { $_->() for splice(@idle) }
subtest 'normalized local suggestions exclude the current row and prioritize exact codes' => sub {
    my $current={id=>100,title=>'ABC-123'};
    my @rows=($current,{id=>9,title=>'abc-1234'},{id=>7,title=>'Abc-123'},
        {id=>2,title=>'ABC1235'},{id=>4,title=>'something else'},undef,{id=>5,title=>[]});
    my $before=Storable::dclone(\@rows);
    my $matches=GCJavDuplicateHints::find_matches(\@rows,$current,'aBc 123','title','id');
    is_deeply([map {$_->{id}} @$matches],[7,9,2],'exact first, then normalized prefix');
    ok($matches->[0]->{exact},'exact match flagged');
    ok(!$matches->[1]->{exact},'partial match not exact');
    is_deeply(\@rows,$before,'lookup never mutates rows');
    is_deeply(GCJavDuplicateHints::find_matches(\@rows,$current,'AB-','title','id'),[],'three normalized characters required');
    is_deeply(GCJavDuplicateHints::find_matches(\@rows,$current,'XYZ','title','id'),[],'no false matches');
    my @large=map {{id=>$_,title=>sprintf('ABC-%05d',$_)}} reverse 1..1000;
    my $limited=GCJavDuplicateHints::find_matches(\@large,undef,'ABC','title','id');
    is(scalar @$limited,8,'eight rows at most');
    is_deeply([map {$_->{id}} @$limited],[1..8],'bounded results in stable order');
};
subtest 'typing populates only the local completion model and marks an exact duplicate' => sub {
    my $f=saved_frame();
    my ($entry,$hints)=attach_hints($f);
    my $completion=$entry->{completion};
    is($completion->{minimum},3,'native popup starts at three characters');
    ok(!$completion->{inline_completion} && !$completion->{inline_selection},'no automatic title insertion');
    ok($completion->{single},'single match still appears');
    $entry->type('TE');
    is(scalar @{$hints->{matches}},0,'short prefix ignored');
    $entry->type('tes');
    is_deeply([map {$_->{title}} @{$hints->{matches}}],['TEST-001','TEST-002'],'matching other records only');
    like($completion->{model}->{rows}->[0]->[0],qr/Ver existente/,'partial row offers viewing');
    $entry->type('test 001');
    is(scalar @{$hints->{matches}},1,'exact match displayed without search');
    ok(!$entry->{icon},'no redundant entry icon');
    is($completion->{wide},0,'compact popup');
    like($completion->{model}->{rows}->[0]->[0],qr/Ya existe/,'exact warning in list too');
    is(count_rows($f),3,'typing never deletes or adds a row');
    is($f->{providerRequests}||0,0,'no network lookup triggered');
    is($dialogs,0,'no modal confirmation during typing');
    $entry->type('New-Code');
    is(scalar @{$hints->{matches}},0,'old suggestions removed');
    ok(!defined($entry->{icon}),'old exact warning removed');
};
subtest 'programmatic title changes, unfocused entry and other panels do not suggest' => sub {
    my $f=saved_frame();
    my ($entry,$hints)=attach_hints($f);
    $entry->type('TES');
    ok(@{$hints->{matches}},'real typing offers hints');
    {
        local $hints->{programmatic}=1;
        $entry->type('TEST-001');
    }
    is(scalar @{$hints->{matches}},0,'programmatic title update clears suggestions');
    $entry->{focus}=0;
    $entry->type('TES');
    is(scalar @{$hints->{matches}},0,'unfocused update is silent');
    $entry->{focus}=1;
    $f->{panel}=bless({data=>{}},'FixturePanel');
    $entry->type('TES');
    is(scalar @{$hints->{matches}},0,'inactive panel cannot show stale suggestions');
};
subtest 'choosing a partial or exact saved-form hint restores the saved code and opens the existing row' => sub {
    for my $query ('TES','TEST-001') {
        my $f=saved_frame();
        my ($entry,$hints)=attach_hints($f);
        $f->{panel}->{data}->{notes}='manual edit retained';
        $entry->type($query);
        $f->{items}->updateSelectedItemInfoFromPanel;
        ok($entry->{completion}->pick(0),'native default insertion suppressed');
        ok($hints->{opening},'Enter search guarded while selection is pending');
        ok(!defined($f->{items}->{selected}),'navigation deferred until idle');
        run_idle();
        is($f->{items}->{selected},0,'existing row selected');
        is(last_row($f)->{title},'TEST-003','saved code restored');
        is(last_row($f)->{notes},'manual edit retained','other information retained');
        is(count_rows($f),3,'saved row not deleted');
        is($f->{providerRequests}||0,0,'opening suggestion is local');
        ok(!$hints->{opening},'normal Enter behavior restored');
    }
};
subtest 'choosing a hint discards only an untouched provisional row' => sub {
    my $f=frame();
    my ($entry,$hints)=attach_hints($f);
    $entry->type('TES');
    $f->{items}->updateSelectedItemInfoFromPanel;
    $entry->{completion}->pick(0);
    run_idle();
    is(count_rows($f),2,'only the blank provisional row discarded');
    is($f->{items}->{selected},0,'existing row selected');
    is($f->{items}->{itemArray}->[0]->{notes},'keep original','original retained');
    $f=frame();
    ($entry,$hints)=attach_hints($f);
    $entry->type('TES');
    $f->{panel}->{data}->{notes}='draft notes';
    $f->{items}->updateSelectedItemInfoFromPanel;
    $entry->{completion}->pick(0);
    run_idle();
    is(count_rows($f),3,'edited unsaved draft retained');
    is(last_row($f)->{notes},'draft notes','draft data intact');
    is($f->{items}->{selected},0,'view action still works');
};
subtest 'stale suggestion or changed source never opens or removes a different row' => sub {
    my $f=frame();
    my ($entry,$hints)=attach_hints($f);
    $entry->type('TES');
    $entry->{completion}->pick(0);
    $entry->type('NEW');
    run_idle();
    ok(!defined($f->{items}->{selected}),'editing before idle cancels old selection');
    is(count_rows($f),3,'no row removed');
    $f=frame();
    ($entry,$hints)=attach_hints($f);
    $entry->type('TES');
    $entry->{completion}->pick(0);
    $f->{items}->{itemArray}->[0]=Storable::dclone($f->{items}->{itemArray}->[0]);
    run_idle();
    ok(!defined($f->{items}->{selected}),'target with reused ID not opened');
    is(count_rows($f),3,'provisional row not removed for stale target');
    $f=frame();
    ($entry,$hints)=attach_hints($f);
    $entry->type('TES');
    $entry->{completion}->pick(0);
    $f->newItem(undef,1);
    run_idle();
    is(count_rows($f),4,'new current row retained');
    ok(!defined($f->{items}->{selected}),'stale source not opened');
    $f=frame();
    ($entry,$hints)=attach_hints($f);
    $entry->type('TES');
    $entry->{completion}->pick(0);
    $entry->{signals}->{destroy}->($entry);
    run_idle();
    is(count_rows($f),3,'destroyed entry cancels navigation');
};
subtest 'a filtered match can be viewed explicitly and all prior duplicate protection remains active' => sub {
    my $f=saved_frame();
    $f->{filterSearch}=bless({hidden=>1},'FixtureFilter');
    my ($entry,$hints)=attach_hints($f);
    $entry->type('TES');
    $entry->{completion}->pick(0);
    run_idle();
    is($f->{showAll},1,'filter cleared only for explicit hidden match');
    is($f->{items}->{selected},0,'hidden existing row selected');
    is($dialogs,0,'no duplicate dialog for viewing a suggestion');
};
subtest 'actual form wiring and existing normalization remain compatible' => sub {
    open my $panelFile,'<:raw',"$FindBin::Bin/../app/lib/gcstar/GCPanel.pm" or die $!;
    my $panelSource=do { local $/; <$panelFile> };
    close $panelFile;
    like($panelSource,qr/GCJavDuplicateHints->attach\(\$widget, \$self\)/,'real editable title attaches hints');
    like($panelSource,qr/local \$hints->\{programmatic\} = 1;.*?->setValue\(\$value\)/s,'programmatic form changes suppressed');
    like($panelSource,qr/return if \$entry->\{gcjavDuplicateHints\}.*?\{opening\}/,'Enter does not also launch search on selection');
    for my $code ('test 001','TEST-001','aBc_123') {
        is(GCJavDuplicateHints::normalize_code($code),DuplicateFixture::_gcjavNormalizedMovieCode($code),'same normalization');
    }
};
our @pasteTimers;
{
    package Glib::Timeout;
    sub add { push @main::pasteTimers, [$_[1],$_[2]] }
    package HintAction;
    sub show { $_[0]->{visible}=1 }
    sub hide { $_[0]->{visible}=0 }
    package Gtk3::Entry;
    sub get_completion { $_[0]->{completion} }
    package Gtk3::EntryCompletion;
    sub complete { $_[0]->{completed}++ }
    sub clear {}
    sub pack_start { push @{$_[0]->{cells}}, $_[1] }
    sub add_attribute {}
    package Gtk3::CellRendererText;
    sub new { bless {},shift }
    sub set_property { $_[0]->{$_[1]}=$_[2] }
    package Gtk3::CellRendererPixbuf;
    sub new { bless {},shift }
    sub set_property { $_[0]->{$_[1]}=$_[2] }
    sub set_fixed_size { $_[0]->{size}=[$_[1],$_[2]] }
}
{
    package Gtk3;
    our $grab;
    sub grab_get_current { $grab }
    package Gtk3::TreeView;
    sub get_model { $_[0]->{model} }
    sub get_mapped { 1 }
    package Gtk3::TreeModelFilter;
    sub get_model { $_[0]->{model} }
}
sub fallback_tick {
    my ($tick)=grep {$_->[0]==320} @pasteTimers;
    $tick->[1]->();
}
subtest 'compact completion reserves space for both labels' => sub {
    my ($store,$completion)=GCJavDuplicateHints::_rich_layout();
    my ($code,$detail)=@{$completion->{cells}}[1,3];
    cmp_ok($code->{'width-chars'},'>=',14,'room for bold code');
    cmp_ok($detail->{'width-chars'},'>=',25,'room for duplicate notice');
    ok(!$detail->{ellipsize},'never shorten the action text');
    ok(!$completion->{wide},'independent of full field width');
};
subtest 'larger suggestion icons leave the cover unchanged' => sub {
    my ($store,$completion)=GCJavDuplicateHints::_rich_layout();
    my ($cover,$icon)=@{$completion->{cells}}[0,2];
    is($icon->{'stock-size'},5,'request 32px GTK icons for both states');
    is_deeply($icon->{size},[40,40],'room for icon and padding');
    is_deeply($cover->{size},[72,66],'same thumbnail cell');
};
sub paste_fixture {
    my ($f,$text,$focus)=@_;
    my ($e,$h)=attach_hints($f);
    $h->{exactAction}=bless {},'HintAction';
    @pasteTimers=();
    $e->{focus}=$focus;
    $e->{signals}->{'paste-clipboard'}->($e);
    $e->type($text);
    my ($retry)=grep {$_->[0]==70} @pasteTimers;
    return ($e,$h,$retry->[1]);
}
subtest 'paste a complete code without Enter, then open using the independent action' => sub {
    my $f=saved_frame();
    my ($e,$h,$retry)=paste_fixture($f,' test-001 ',1);
    ok(!$h->{exactAction}->{visible},'wait for native popup');
    is($retry->(),0,'single check after paste');
    fallback_tick();
    ok($h->{exactAction}->{visible},'action available without popup');
    is($e->{completion}->{completed},1,'explicit completion requested');
    is($f->{providerRequests}||0,0,'no remote request');
    is($dialogs,0,'no modal dialog');
    $h->choose_exact;
    run_idle();
    is($f->{items}->{selected},0,'existing record selected');
    is(last_row($f)->{title},'TEST-003','saved code restored');
};
subtest 'context menu paste recovers when focus returns' => sub {
    my $f=frame();
    my ($e,$h,$retry)=paste_fixture($f,'TEST001',0);
    ok(!$h->{exactAction}->{visible},'no action while unfocused');
    ok($retry->(),'waits briefly for focus');
    $e->{focus}=1;
    is($retry->(),0,'finishes on focus return');
    fallback_tick();
    ok($h->{exactAction}->{visible},'duplicate visible');
    $e->type('TES');
    ok(!$h->{exactAction}->{visible},'partial code hides action');
    $h->choose_exact;
    is(scalar @idle,0,'partial text cannot open an exact hit');
};
subtest 'show only one exact warning' => sub {
    my $f=frame();
    my ($e,$h,$retry)=paste_fixture($f,'TEST-001',1);
    $retry->();
    my $filter=bless {model=>$h->{model}},'Gtk3::TreeModelFilter';
    local $Gtk3::grab=bless {model=>$filter},'Gtk3::TreeView';
    fallback_tick();
    ok(!$h->{exactAction}->{visible},'native popup suppresses button');
    ($e,$h,$retry)=paste_fixture($f,'TEST-001',1);
    $retry->();
    fallback_tick();
    ok($h->{exactAction}->{visible},'unrelated popup does not suppress action');
};
subtest 'stale paste cannot reopen suggestions after editing or closing' => sub {
    my $f=frame();
    my ($e,$h,$retry)=paste_fixture($f,'TEST-001',1);
    $e->type('OTHER');
    fallback_tick();
    is($retry->(),0,'stale event cancelled');
    ok(!$h->{exactAction}->{visible},'old warning gone');
    ok(!$e->{completion}->{completed},'no stale popup');
    ($e,$h,$retry)=paste_fixture($f,'TEST-001',1);
    $e->{signals}->{destroy}->($e);
    is($retry->(),0,'destroy cancels check');
    is(count_rows($f),3,'typing never deletes a record');
};
done_testing;
