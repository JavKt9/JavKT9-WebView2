use strict;
use warnings;
use FindBin;
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use File::Path qw(make_path);
use Cwd ();

# Exercise the actual GCData routines without GTK or an installed backend.
# The adapter methods below are mocks; image copies use real temporary files.
my $source = $ENV{JAVKT9_GCDATA_TEST_SOURCE}
    || "$FindBin::Bin/../app/lib/gcstar/GCData.pm";
open my $fh, '<:raw', $source or die "Cannot read GCData: $!";
my $code = do { local $/; <$fh> };
close $fh;
my ($methods) = $code =~ /(^    sub movePictures\b.*?)(?=^    sub getSummary\b)/ms;
die "Cannot locate movePictures and save" unless defined $methods;
{
    package GCUtils;
    sub getDisplayedImage { return defined($_[0]) && -f $_[0] ? $_[0] : '' }
}
{
    package GCItems;
    use File::Copy qw(copy move);
    use File::Path qw(mkpath);
    use File::Basename qw(dirname basename);
    sub localName { $_[0] }
    sub getItemsListFiltered { $_[0]->{itemArray} }
    sub displayCurrent {}
    sub addMarkedPictures {}
    sub removeMarkedPictures {}
    sub getBackend { $_[0]->{backend} }
}
my $loaded = eval "package GCItems;\n$methods\n1;";
die $@ unless $loaded;

{
    package ImageTransferTestParent;
    sub getUniqueImageFileName {
        my ($self,$suffix) = @_;
        return shift @{$self->{destinations}} unless $self->{derive_suffix_paths};
        push @{$self->{suffixes}}, $suffix;
        my $index = scalar @{$self->{suffixes}};
        return File::Spec->catfile($self->{dest_dir}, "cover-$index".$suffix);
    }
    sub endProgress {}
    sub removeUpdatedMark { $_[0]->{marked_saved} = 1 }
}
{
    package ImageTransferTestBackend;
    sub save {
        my ($self, $items) = @_;
        $self->{calls}++;
        $self->{originals_present_at_save} = !grep { !-f $_ } @{$self->{originals}};
        $self->{destinations_exist_at_save} = !grep { !-f $_->{image} } @$items;
        return $self->{fail} ? { error => ['mock backend failure'] } : {};
    }
}
{
    package ImageTransferTestOptions;
    sub file { $_[0]->{file} }
}

sub put_file {
    my ($path, $bytes) = @_;
    open my $out, '>:raw', $path or die "Cannot write fixture: $!";
    print {$out} $bytes or die $!;
    close $out or die $!;
}
sub contents {
    my ($p) = @_;
    open my $in, '<:raw', $p or return undef;
    my $data = do { local $/; <$in> };
    close $in;
    return $data;
}
sub fixture {
    my (%args) = @_;
    my $root = tempdir(CLEANUP => 1);
    my $old = File::Spec->catdir($root, $args{name_variants} ? 'original.with.dot' : 'original');
    my $new = File::Spec->catdir($root, 'destination');
    make_path($old, $new);
    my @src = map { File::Spec->catfile($old, "cover-$_.jpg") } 1, 2;
    my @dst = map { File::Spec->catfile($new, "cover-$_.jpg") } 1, 2;
    if ($args{name_variants}) {
        @src = (File::Spec->catfile($old, 'cover-without-extension'),
                File::Spec->catfile($old, 'cover.with.dots.PNG'));
        @dst = (File::Spec->catfile($new, 'cover-1'),
                File::Spec->catfile($new, 'cover-2.PNG'));
    }
    put_file($src[0], 'fixture-one');
    put_file($src[1], 'fixture-two');
    my $bad = File::Spec->catfile($new, 'missing-directory', 'bad.jpg');
    my @planned = @dst;
    $planned[$args{fail_at}-1] = $bad if $args{fail_at};
    put_file($dst[1], 'existing') if $args{collision};
    my @refs = $args{shared} ? ($src[0], $src[0]) : @src;
    my $items = [
        { title => 'Record 1', image => $refs[0] },
        { title => 'Record 2', image => $refs[1] },
    ];
    my $parent = bless {destinations => \@planned, derive_suffix_paths => $args{name_variants},
                        dest_dir => $new, suffixes => []}, 'ImageTransferTestParent';
    my $backend = bless {originals => \@src, calls => 0, fail => $args{backend_fail}},
        'ImageTransferTestBackend';
    my $old_gcs = File::Spec->catfile($root, 'old.gcs');
    my $instance = bless {
        parent => $parent, backend => $backend, currentItem => -1,
        options => bless({file => File::Spec->catfile($root, 'new.gcs')}, 'ImageTransferTestOptions'),
        model => {fieldsImage => ['image'], commonFields => {title => 'title'}},
        itemArray => $items, loaded => {information => {}},
        previousFile => $old_gcs, newImagesDirectory => $new,
        oldImagesDirectory => {Cwd::realpath($old) => 1},
        copyImagesWhenChangingDir => $args{copy} || 0,
    }, 'GCItems';
    return ($instance, \@src, \@dst, $old_gcs, $backend, $root);
}
sub refs { [map { $_->{image} } @{$_[0]->{itemArray}}] }

local $ENV{GCS_PROFILING} = 0;
subtest 'copy mode, save succeeds' => sub {
    my ($i,$s,$d,undef,$b) = fixture(copy=>1);
    my ($ok) = $i->save;
    ok($ok, 'save succeeded');
    is_deeply(refs($i), $d, 'all references changed');
    is(contents($d->[0]), 'fixture-one', 'first copy intact');
    is(contents($d->[1]), 'fixture-two', 'second copy intact');
    ok(-f $s->[0] && -f $s->[1], 'originals retained');
    ok($b->{destinations_exist_at_save}, 'new images exist before backend save');
};
subtest 'move mode, successful save removes originals afterward' => sub {
    my ($i,$s,$d,undef,$b) = fixture();
    my ($ok) = $i->save;
    ok($ok, 'save succeeded');
    ok($b->{originals_present_at_save}, 'both originals still present at backend save');
    ok($b->{destinations_exist_at_save}, 'new images exist before backend save');
    is_deeply(refs($i), $d, 'all references changed');
    ok(!-e $s->[0] && !-e $s->[1], 'originals removed after success');
    is(contents($d->[0]), 'fixture-one', 'first destination intact');
    is(contents($d->[1]), 'fixture-two', 'second destination intact');
};
subtest 'later transfer fails, no partial changes in either mode' => sub {
    for my $copy (0,1) {
        my ($i,$s,$d,$old,$b) = fixture(copy=>$copy, fail_at=>2);
        my ($ok,$error) = $i->save;
        ok(!$ok, "copy=$copy reports failure");
        like(($error||[])->[1]||'', qr/Cannot copy image/, 'diagnostic identifies transfer failure');
        is_deeply(refs($i), $s, 'references unchanged');
        ok(-f $s->[0] && -f $s->[1], 'originals retained');
        ok(!-e $d->[0] && !-e $d->[1], 'no staged copies remain');
        is($i->{previousFile},$old,'previous catalog retained for retry');
        ok(defined $i->{newImagesDirectory}, 'pending transfer retained for retry');
        is($b->{calls},0,'backend not invoked');
        $i->{parent}{destinations} = [@$d];
        ($ok) = $i->save;
        ok($ok,'retry succeeds');
        is_deeply(refs($i), $d, 'retry updates references');
    }
};
subtest 'first failed transfer aborts without changes' => sub {
    my ($i,$s,$d,undef,$b) = fixture(fail_at=>1);
    my ($ok) = $i->save;
    ok(!$ok,'failure reported');
    is_deeply(refs($i), $s, 'references unchanged');
    ok(-f $s->[0] && -f $s->[1], 'originals retained');
    is($b->{calls},0, 'backend not invoked');
};
subtest 'backend fails after copies: preserve original and new files' => sub {
    my ($i,$s,$d,undef,$b) = fixture(backend_fail=>1);
    my ($ok,$error) = $i->save;
    ok(!$ok,'backend error reported');
    is_deeply($error,['mock backend failure'],'backend error preserved');
    ok($b->{originals_present_at_save},'originals present at attempted save');
    ok(-f $s->[0] && -f $s->[1], 'originals retained');
    ok(-f $d->[0] && -f $d->[1], 'copies retained for safe recovery');
};
subtest 'shared source is copied for both fields before removing it' => sub {
    my ($i,$s,$d,undef,$b) = fixture(shared=>1);
    my ($ok) = $i->save;
    ok($ok,'save succeeded');
    is_deeply(refs($i), $d, 'both records reference valid destinations');
    is(contents($d->[0]),'fixture-one','first copy intact');
    is(contents($d->[1]),'fixture-one','second copy intact');
    ok(!-e $s->[0], 'shared original removed after save');
    ok(-f $s->[1], 'unreferenced source not removed');
};
subtest 'unexpected destination collision never overwrites it' => sub {
    my ($i,$s,$d,undef,$b) = fixture(collision=>1);
    my ($ok) = $i->save;
    ok(!$ok,'collision reported');
    is(contents($d->[1]),'existing','existing file untouched');
    ok(!-e $d->[0], 'earlier staged copy removed');
    is_deeply(refs($i), $s, 'references unchanged');
    ok(-f $s->[0] && -f $s->[1], 'originals retained');
    is($b->{calls},0,'backend not invoked');
};
subtest 'partial copy failure removes only the new partial file' => sub {
    my ($i,$s,$d,undef,$b) = fixture();
    my $real_copy = \&GCItems::copy;
    {
        no warnings 'redefine';
        local *GCItems::copy = sub {
            my ($source,$target) = @_;
            if ($target eq $d->[1]) {
                put_file($target, 'incomplete');
                $! = 28;
                return 0;
            }
            return $real_copy->(@_);
        };
        my ($ok) = $i->save;
        ok(!$ok,'partial copy failure reported');
    }
    ok(-f $s->[0] && -f $s->[1], 'originals retained');
    ok(!-e $d->[0] && !-e $d->[1], 'complete and partial staged copies removed');
    is_deeply(refs($i), $s, 'references unchanged');
    is($b->{calls},0,'backend not invoked');
};
subtest 'extensionless image in a dotted directory, copy mode' => sub {
    my ($i,$s,$d,undef,$b) = fixture(copy=>1, name_variants=>1);
    my ($ok) = $i->save;
    ok($ok,'save succeeded');
    is_deeply($i->{parent}{suffixes},['','.PNG'],'only basename extension is used');
    is_deeply(refs($i),$d,'new references use valid filenames');
    is(contents($d->[0]),'fixture-one','extensionless image copied');
    is(contents($d->[1]),'fixture-two','uppercase extension preserved');
    ok(-f $s->[0] && -f $s->[1],'originals retained');
};
subtest 'relative temporary image without extension, first save' => sub {
    my ($i,$s,$d,undef,$b,$root) = fixture(name_variants=>1);
    my $cwd = Cwd::getcwd();
    my $program = File::Spec->catdir($root,'program');
    make_path($program);
    $i->{itemArray}[0]{image} = '../original.with.dot/cover-without-extension';
    $i->{itemArray}[1]{image} = '../original.with.dot/cover.with.dots.PNG';
    chdir($program) or die "Cannot enter fixture program directory: $!";
    my ($ok,$error);
    my $ran = eval { ($ok,$error) = $i->save; 1 };
    my $exception = $@;
    chdir($cwd) or die "Cannot restore working directory: $!";
    die $exception unless $ran;
    ok($ok,'first save succeeded');
    is_deeply($i->{parent}{suffixes},['','.PNG'],'relative directories never enter a suffix');
    is_deeply(refs($i),$d,'references point to newly stored images');
    is(contents($d->[0]),'fixture-one','extensionless image stored');
    is(contents($d->[1]),'fixture-two','image with extension stored');
    ok($b->{originals_present_at_save},'temporary originals preserved until backend save');
    ok(!-e $s->[0] && !-e $s->[1],'temporary originals removed after success');
};
done_testing;
