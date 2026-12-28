use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../app/lib/gcstar";
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use File::Path qw(make_path);
use JSON::PP ();

BEGIN {
    if ($ENV{JAVKT9_FAVORITES_TEST_SOURCE}) {
        require $ENV{JAVKT9_FAVORITES_TEST_SOURCE};
    } else {
        require GCJavPersonFavorites;
    }
}

# All data is synthetic and isolated in a temporary directory. The production
# favorites path is never used by the tests.
sub fixture {
    my $dir = tempdir(CLEANUP => 1);
    my $file = File::Spec->catfile($dir, 'person-favorites.json');
    return (GCJavPersonFavorites->new(file => $file), $file, "$file.bak", $dir);
}
sub read_file {
    my ($p) = @_;
    open my $fh, '<:raw', $p or return undef;
    my $value = do { local $/; <$fh> };
    close $fh;
    return defined($value) ? $value : '';
}
sub write_file {
    my ($p,$value) = @_;
    open my $fh, '>:raw', $p or die $!;
    print {$fh} $value or die $!;
    close $fh or die $!;
}
sub encoded {
    my ($actors,$directors,$version) = @_;
    return JSON::PP->new->utf8->canonical->pretty->encode({
        version => defined($version) ? $version : 1,
        actors => $actors || {},
        directors => $directors || {},
    });
}
sub archives {
    my ($dir) = @_;
    opendir my $dh, $dir or die $!;
    my @files = map { File::Spec->catfile($dir,$_) }
        grep { /^person-favorites-corrupt-/ } readdir($dh);
    closedir $dh;
    return @files;
}
sub capture {
    my ($cb) = @_;
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    my $value = eval { $cb->() };
    my $error = $@;
    return ($value,$error,join('',@warnings));
}
subtest 'new profile and normal updates mirror latest snapshot' => sub {
    my ($s,$file,$backup) = fixture();
    is_deeply($s->list('actors'),[],'new list is empty');
    ok(!-e $file && !-e $backup,'empty read does not create data');
    my $name = 'Sample '.chr(233);
    ok($s->set_favorite('actors',"  $name  ",1),'add actor');
    is(read_file($backup),read_file($file),'first valid snapshot matches primary');
    ok($s->set_favorite('directors','Example Director',1),'add director');
    is(read_file($backup),read_file($file),'second snapshot matches primary');
    my $other = GCJavPersonFavorites->new(file=>$file);
    ok($other->is_favorite('actors',uc($name)),'case-insensitive favorite persisted');
    is_deeply($other->list('actors'),[$name],'original Unicode spelling preserved');
    is_deeply($other->list('directors'),['Example Director'],'director persisted');
    is($s->set_favorite('actors',$name,0),0,'remove actor');
    is_deeply($s->list('actors'),[],'removal persisted');
    is(read_file($backup),read_file($file),'snapshot mirrors deletion');
};
subtest 'damaged primary is archived and restored from latest backup' => sub {
    my ($s,$file,$backup,$dir) = fixture();
    $s->set_favorite('actors','Sample One',1);
    $s->set_favorite('directors','Sample Two',1);
    my $saved = read_file($file);
    write_file($file,'{broken json');
    my ($list,$error,$warning) = capture(sub { $s->list('actors') });
    is($error,'','recovery succeeds');
    is_deeply($list,['Sample One'],'actor recovered');
    like($warning,qr/recovered/i,'recovery logged');
    is(read_file($file),$saved,'original valid contents restored');
    is(read_file($backup),$saved,'backup not overwritten by damage');
    my @a=archives($dir);
    is(scalar @a,1,'damaged file archived');
    is(read_file($a[0] || ''),'{broken json','archived raw bytes preserved');
    my ($directors,$e) = capture(sub { $s->list('directors') });
    is($e,'','store remains usable');
    is_deeply($directors,['Sample Two'],'latest director recovered');
};
subtest 'empty primary and corrupt archive use distinct paths' => sub {
    my ($s,$file,$backup,$dir) = fixture();
    $s->set_favorite('actors','Sample',1);
    for my $bad ('','{bad') {
        write_file($file,$bad);
        my ($list,$error) = capture(sub { $s->list('actors') });
        is($error,'','recovered from damaged primary');
        is_deeply($list,['Sample'],'favorite preserved');
    }
    my @a=archives($dir);
    is(scalar @a,2,'separate recovery archives');
    is_deeply([sort map { read_file($_) } @a],['','{bad'],'neither damaged file overwritten');
};
subtest 'missing primary restored from validated backup' => sub {
    my ($s,$file,$backup,$dir) = fixture();
    $s->set_favorite('actors','Sample',1);
    my $saved=read_file($file);
    unlink $file or die $!;
    my ($list,$error)=capture(sub { $s->list('actors') });
    is($error,'','missing file restored');
    is_deeply($list,['Sample'],'backup recovered');
    is(read_file($file),$saved,'primary recreated');
    is(scalar(archives($dir)),0,'no archive needed for missing file');
};
subtest 'corrupt primary with no backup fails closed' => sub {
    my ($s,$file,$backup)=fixture();
    write_file($file,'{bad');
    my (undef,$error)=capture(sub { $s->list('actors') });
    like($error,qr/no backup exists/i,'read rejects unprotected data');
    (undef,$error)=capture(sub { $s->set_favorite('actors','Another',1) });
    like($error,qr/no backup exists/i,'write rejects unprotected data');
    is(read_file($file),'{bad','damaged primary preserved');
    ok(!-e $backup,'no empty backup silently created');
};
subtest 'both files invalid: neither one replaced' => sub {
    my ($s,$file,$backup)=fixture();
    write_file($file,'{bad');
    write_file($backup,'{"version":1}');
    my (undef,$error)=capture(sub { $s->set_favorite('actors','Another',1) });
    like($error,qr/backup is invalid/i,'invalid backup rejected');
    is(read_file($file),'{bad','primary untouched');
    is(read_file($backup),'{"version":1}','backup untouched');
};
subtest 'invalid JSON schema recovers without discarding valid snapshot' => sub {
    my ($s,$file,$backup)=fixture();
    $s->set_favorite('actors','Valid',1);
    my $saved=read_file($file);
    for my $bad (encoded({wrong=>{}},{}), encoded({name=>'Name'},{},2)) {
        write_file($file,$bad);
        my ($list,$error)=capture(sub { $s->list('actors') });
        is($error,'','invalid schema handled');
        is_deeply($list,['Valid'],'valid favorite recovered');
        is(read_file($backup),$saved,'valid backup intact');
    }
};
subtest 'legacy local file and external restoration refresh snapshot' => sub {
    my ($s,$file,$backup)=fixture();
    my $legacy=encoded({legacy=>'Legacy'},{});
    write_file($file,$legacy);
    is_deeply($s->list('actors'),['Legacy'],'existing data compatible');
    is(read_file($backup),$legacy,'first read mirrors legacy primary');
    my $restored=encoded({}, {restored=>'Restored'});
    write_file($file,$restored);
    is_deeply($s->list('directors'),['Restored'],'restored valid file respected');
    is(read_file($backup),$restored,'snapshot reflects restored collection');
    write_file($backup,'{broken backup');
    is_deeply($s->list('directors'),['Restored'],'valid primary remains authoritative');
    is(read_file($backup),$restored,'invalid backup repaired');
};
subtest 'failure protecting current data prevents mutation, reads still work' => sub {
    my ($s,$file,$backup)=fixture();
    my $saved=encoded({existing=>'Existing'},{});
    write_file($file,$saved);
    make_path($backup);
    my ($list,$error,$warning)=capture(sub { $s->list('actors') });
    is($error,'','valid primary remains readable');
    is_deeply($list,['Existing'],'existing favorites accessible');
    like($warning,qr/backup could not be updated/i,'backup error logged');
    (undef,$error)=capture(sub { $s->set_favorite('actors','Another',1) });
    like($error,qr/Cannot protect favorites before change/i,'mutation blocked');
    is(read_file($file),$saved,'primary not changed');
    ok(-d $backup,'unexpected directory not removed');
};
subtest 'post-save backup failure retains old snapshot and new primary' => sub {
    my ($s,$file,$backup)=fixture();
    $s->set_favorite('actors','Existing',1);
    my $before=read_file($file);
    my $real=GCJavPersonFavorites->can('_mirror_backup');
    if (!$real) { fail('backup helper not implemented'); return }
    my ($result,$error,$warning);
    {
        no warnings 'redefine';
        my $calls=0;
        local *GCJavPersonFavorites::_mirror_backup = sub {
            die 'simulated post-save failure' if ++$calls == 2;
            return $real->(@_);
        };
        ($result,$error,$warning)=capture(sub { $s->set_favorite('actors','Another',1) });
    }
    is($result,1,'saved primary reported as success');
    is($error,'','no false error after successful primary write');
    like($warning,qr/backup could not be updated/i,'failed new snapshot logged');
    is(read_file($backup),$before,'old valid snapshot preserved');
    my $decoded=JSON::PP->new->utf8->decode(read_file($file));
    is($decoded->{actors}{another},'Another','new primary persisted');
    is_deeply($s->list('actors'),['Another','Existing'],'next read sees new primary');
    is(read_file($backup),read_file($file),'next read refreshes snapshot');
};
subtest 'failed primary write leaves both existing files intact' => sub {
    my ($s,$file,$backup)=fixture();
    $s->set_favorite('actors','Existing',1);
    my $before=read_file($file);
    my $real=GCJavPersonFavorites->can('_write_atomic');
    if (!$real) { fail('atomic write helper not implemented'); return }
    my $error;
    {
        no warnings 'redefine';
        local *GCJavPersonFavorites::_write_atomic = sub {
            die 'simulated primary write failure' if $_[0] eq $file;
            return $real->(@_);
        };
        (undef,$error)=capture(sub { $s->set_favorite('actors','Another',1) });
    }
    like($error,qr/simulated primary write failure/,'save failure propagated');
    is(read_file($file),$before,'old primary preserved');
    is(read_file($backup),$before,'valid backup preserved');
};
done_testing;
