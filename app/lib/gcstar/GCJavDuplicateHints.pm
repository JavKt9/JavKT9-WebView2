package GCJavDuplicateHints;

use strict;
use warnings;
use Scalar::Util qw(refaddr weaken);

# Same normalization as the existing duplicate detector.
sub normalize_code
{
    my ($code) = @_;
    return '' unless defined($code) && !ref($code);
    $code = uc($code);
    $code =~ s/[^A-Z0-9]//g;
    return $code;
}

# Return a small, deterministic, local-only list. Never change a catalog row.
sub find_matches
{
    my ($rows, $current, $query, $titleField, $idField) = @_;
    my $prefix = normalize_code($query);
    return [] unless length($prefix) >= 3 && ref($rows) eq 'ARRAY'
        && $titleField && $idField;
    my @matches;
    my $currentAddress = ref($current) eq 'HASH' ? refaddr($current) : 0;
    for my $idx (0..$#$rows)
    {
        my $row = $rows->[$idx];
        next unless ref($row) eq 'HASH' && refaddr($row) != $currentAddress
            && defined($row->{$idField}) && !ref($row->{$idField});
        my $code = normalize_code($row->{$titleField});
        next unless length($code) && index($code, $prefix) == 0;
        my $exact = $code eq $prefix ? 1 : 0;
        # Keep only the eight best matches, even when a common prefix
        # matches thousands of records in a large collection.
        if (@matches == 8)
        {
            my $last = $matches[-1];
            next if $exact < $last->{exact}
                || ($exact == $last->{exact} && $code ge $last->{code});
        }
        push @matches, {
            row => $row, id => $row->{$idField}, title => $row->{$titleField},
            code => $code, exact => $exact, index => $idx,
        };
        @matches = sort {
            $b->{exact} <=> $a->{exact} || $a->{code} cmp $b->{code}
                || $a->{index} <=> $b->{index}
        } @matches;
        pop @matches if @matches > 8;
    }
    return \@matches;
}

# Four columns beyond the V3 text/index pair. Text stays plain so that
# the catalog can never inject markup into a completion.
sub _rich_layout
{
    my $model = Gtk3::ListStore->new('Glib::String', 'Glib::Int',
        'Gtk3::Gdk::Pixbuf', 'Glib::String', 'Glib::String', 'Glib::String');
    my $completion = Gtk3::EntryCompletion->new;
    $completion->set_popup_set_width(0);
    $completion->set_model($model);
    $completion->set_text_column(0);
    $completion->clear;

    my $cover = Gtk3::CellRendererPixbuf->new;
    $cover->set_fixed_size(72, 66);
    $completion->pack_start($cover, 0);
    $completion->add_attribute($cover, pixbuf => 2);

    my $code = Gtk3::CellRendererText->new;
    $code->set_property('weight', 700);
    $code->set_property('xpad', 6);
    $code->set_property('ypad', 6);
    # GTK uses the minimum width for a content-sized popup. Reserve enough
    # for a standard code in bold, and let the fixed label size itself.
    $code->set_property('width-chars', 14);
    $code->set_property('max-width-chars', 22);
    $code->set_property('ellipsize', 'end');
    $completion->pack_start($code, 0);
    $completion->add_attribute($code, text => 3);

    my $icon = Gtk3::CellRendererPixbuf->new;
    $icon->set_property('stock-size', 5); # GTK_ICON_SIZE_DND (32px)
    $icon->set_fixed_size(40, 40);
    $completion->pack_start($icon, 0);
    $completion->add_attribute($icon, 'icon-name' => 4);

    my $detail = Gtk3::CellRendererText->new;
    $detail->set_property('width-chars', 25);
    $detail->set_property('xpad', 4);
    $detail->set_property('ypad', 6);
    $completion->pack_start($detail, 1);
    $completion->add_attribute($detail, text => 5);
    return ($model, $completion);
}

sub _cover_path
{
    my ($file, $path) = @_;
    return unless defined($path) && !ref($path) && length($path);
    $path =~ tr{\\}{/};
    return if $path =~ m{^//|[\x00-\x1f]} || $path =~ m{:(?!/)} ||
        ($path =~ /:/ && $path !~ m{^[a-z]:/[^:]*$}i);
    if ($path !~ m{^(?:[A-Za-z]:/|/)})
    {
        return unless defined($file) && !ref($file);
        $file =~ tr{\\}{/};
        return unless $file =~ m{^(?:[a-z]:/|/(?!/))}i;
        $file =~ s{[^/]+$}{};
        $path = $file . $path;
    }
    return if $path =~ m{^//|[\x00-\x1f]} || ($path =~ /:/ && $path !~ m{^[a-z]:/[^:]*$}i);
    return $path;
}

sub _thumbnail
{
    my ($self, $path) = @_;
    my $native = defined(&GCUtils::localName) ? GCUtils::localName($path) : $path;
    return unless -f $native;
    my @st = stat($native);
    return unless @st && $st[7] > 0 && $st[7] <= 16 * 1024 * 1024;
    my $key = join("\0", $path, @st[7,9]);
    return $self->{cache}{$key} if exists $self->{cache}{$key};
    # Extensionless managed artwork is common. Only decode raster covers.
    open my $fh, '<:raw', $native or return;
    my $head = '';
    read($fh, $head, 12);
    close $fh;
    return unless $head =~ /\A(?:\xff\xd8\xff|\x89PNG\r\n\x1a\n|GIF8[79]a|RIFF....WEBP)/s;
    my $pix = eval { Gtk3::Gdk::Pixbuf->new_from_file_at_scale($path, 64, 58, 1) };
    return unless $pix;
    $self->{cache}{$key} = $pix;
    push @{$self->{cacheKeys}}, $key;
    if (@{$self->{cacheKeys}} > 48)
    {
        my $old = shift @{$self->{cacheKeys}};
        delete $self->{cache}{$old};
    }
    return $pix;
}

sub _schedule_covers
{
    my ($self, $coverField) = @_;
    return unless $coverField && $self->{rich};
    my $gen = $self->{generation};
    my $weak = $self;
    weaken($weak);
    # Wait for a short typing pause, then decode at most one cover per idle.
    Glib::Timeout->add(160, sub {
        return 0 unless $weak && $weak->{generation} == $gen && $weak->{entry};
        my $i = 0;
        Glib::Idle->add(sub {
            my $s = $weak;
            return 0 unless $s && $s->{generation} == $gen && $s->{entry}
                && $s->{window} && !$s->{opening} && $s->{entry}->has_focus;
            my $match = $s->{matches}[$i++] or return 0;
            eval {
                my $window = $s->{window};
                my $row = $window->{items}{itemArray}[$match->{index}];
                if (ref($row) eq 'HASH' && refaddr($row) == refaddr($match->{row}))
                {
                    my $path = _cover_path($window->{options}->file, $row->{$coverField});
                    my $pix = $path ? $s->_thumbnail($path) : undef;
                    $s->{model}->set($match->{iter}, 2, $pix)
                        if $pix && $s->{generation} == $gen;
                }
                1;
            };
            return $i < @{$s->{matches}} ? 1 : 0;
        });
        return 0;
    });
}

# Gtk3 is already loaded by the form. Keep the matcher testable without GTK.
sub attach
{
    my ($class, $entry, $panel) = @_;
    my $window = $panel->{parent};
    return undef unless $window && $entry->isa('Gtk3::Entry');
    my ($model, $completion) = eval { _rich_layout() };
    my $rich = $model && $completion ? 1 : 0;
    if (!$rich)
    {
        warn "JavKT9: using plain duplicate hints: $@" if $@ && $entry->can('get_completion');
        $model = Gtk3::ListStore->new('Glib::String', 'Glib::Int');
        $completion = Gtk3::EntryCompletion->new;
        $completion->set_popup_set_width(0);
        $completion->set_model($model);
        $completion->set_text_column(0);
    }
    # The bounded model already contains normalized matches; do not ask GTK
    # to compare its case-folded raw text against the display labels again.
    $completion->set_match_func(sub { 1 }, undef);
    $completion->set_minimum_key_length(3);
    $completion->set_inline_completion(0);
    $completion->set_inline_selection(0);
    $completion->set_popup_single_match(1);
    $completion->set_popup_completion(1);

    my $self = bless {
        entry => $entry, panel => $panel, window => $window, model => $model,
        rich => $rich, matches => [], generation => 0, opening => 0, programmatic => 0,
    }, $class;
    weaken($self->{entry});
    weaken($self->{panel});
    weaken($self->{window});

    # Connect before attaching completion so the model is ready when GTK
    # schedules its normal completion popup on the same changed signal.
    # Observe the GTK paste action only. Never request clipboard contents.
    $entry->signal_connect('paste-clipboard' => sub {
        my $token = ++$self->{pasteSerial};
        $self->{pendingPaste} = $token;
        my $weak = $self;
        weaken($weak);
        Glib::Timeout->add(1200, sub {
            delete $weak->{pendingPaste} if $weak && ($weak->{pendingPaste} || 0) == $token;
            return 0;
        });
    });
    $entry->signal_connect('changed' => sub {
        my $paste = delete $self->{pendingPaste};
        if ($self->{programmatic}) { $self->clear; return }
        eval {
            $self->refresh;
            $self->_after_paste if $paste;
            1;
        } or do {
            warn "JavKT9 duplicate hints: $@";
            eval { $self->clear };
        };
    });
    $completion->signal_connect('match-selected' => sub {
        my ($completion, $store, $iter) = @_;
        eval {
            my ($index) = $store->get($iter, 1);
            $self->choose($index);
            1;
        } or do {
            $self->{opening} = 0;
            warn "JavKT9 duplicate hints selection: $@";
        };
        # Always stop GTK's default insertion of the display label.
        return 1;
    });
    $entry->signal_connect('destroy' => sub {
        $self->{generation}++;
        $self->{matches} = [];
        delete @{$self}{qw(source query entry model cache cacheKeys exactAction pendingPaste)};
    });
    $entry->set_completion($completion);
    return $self;
}

sub clear
{
    my ($self) = @_;
    $self->{generation}++;
    $self->{matches} = [];
    delete @{$self}{qw(source query pendingPaste)};
    $self->{exactAction}->hide if $self->{exactAction};
    $self->{model}->clear if $self->{model};
}

# The GTK completion owns a filtered view of this specific list store.
# Ignore grabs from context menus and other entries.
sub _owns_view
{
    my ($widget, $store) = @_;
    if ($widget->isa('Gtk3::TreeView')) {
        my $model = $widget->get_model or return 0;
        $model = $model->get_model if $model->isa('Gtk3::TreeModelFilter');
        return $model && refaddr($model) == refaddr($store);
    }
    return 0 unless $widget->isa('Gtk3::Container');
    my @children = $widget->get_children;
    @children = @{$children[0]} if @children == 1 && ref($children[0]) eq 'ARRAY';
    for my $child (@children) {
        return 1 if _owns_view($child, $store);
    }
    return 0;
}

sub _popup_visible
{
    my ($self) = @_;
    my $grab = eval { Gtk3::grab_get_current() };
    return 1 if $grab && eval { $grab->get_mapped && _owns_view($grab, $self->{model}) };
    my @tops = eval { Gtk3::Window::list_toplevels() };
    @tops = @{$tops[0]} if @tops == 1 && ref($tops[0]) eq 'ARRAY';
    for my $top (@tops) {
        return 1 if eval { $top->get_mapped && $top->get_window_type eq 'popup'
                           && _owns_view($top, $self->{model}) };
    }
    return 0;
}

sub _schedule_fallback
{
    my ($self) = @_;
    return unless $self->{exactAction};
    my $gen = $self->{generation};
    my $weak = $self;
    weaken($weak);
    Glib::Timeout->add(320, sub {
        my $s = $weak or return 0;
        my $entry = $s->{entry} or return 0;
        return 0 unless $s->{generation} == $gen && !$s->{opening}
            && $s->{exactAction} && $entry->has_focus && $entry->get_text eq $s->{query};
        $s->{exactAction}->show unless $s->_popup_visible;
        return 0;
    });
}

sub refresh
{
    my ($self) = @_;
    $self->clear;
    my ($entry, $panel, $window) = @{$self}{qw(entry panel window)};
    return unless $entry && $panel && $window && !$self->{opening}
        && $entry->has_focus && $window->{panel}
        && refaddr($panel) == refaddr($window->{panel});
    my $query = $entry->get_text;
    return unless length(normalize_code($query)) >= 3;
    my $row = $window->_gcjavCurrentSavedSearchRow or return;
    my $fields = $window->{model}->{commonFields};
    my $matches = find_matches($window->{items}->{itemArray}, $row, $query,
                               $fields->{title}, $fields->{id});
    return unless @$matches;
    $self->{query} = $query;
    $self->{source} = $row;
    $self->{matches} = $matches;
    for my $i (0..$#$matches)
    {
        my $match = $matches->[$i];
        my $label = $match->{title} . ($match->{exact} ? '  (Ya existe)' : '  (Ver existente)');
        my $iter = $self->{model}->append;
        if ($self->{rich})
        {
            $match->{iter} = $iter;
            $self->{model}->set($iter, 0, $label, 1, $i, 3, $match->{title},
                4, ($match->{exact} ? 'dialog-warning' : 'edit-find'),
                5, ($match->{exact} ? "Ya existe en tu colecci\x{f3}n" : 'Ver ficha existente'));
        }
        else
        {
            $self->{model}->set($iter, 0, $label, 1, $i);
        }
    }
    $self->_schedule_fallback if $matches->[0]->{exact};
    $self->_schedule_covers($fields->{cover});
}

sub _after_paste
{
    my ($self) = @_;
    my $gen = $self->{generation};
    my $entry = $self->{entry} or return;
    my $text = $entry->get_text;
    my $weak = $self;
    weaken($weak);
    my $tries = 0;
    Glib::Timeout->add(70, sub {
        my $s = $weak or return 0;
        my $e = $s->{entry} or return 0;
        return 0 if $s->{generation} != $gen || $s->{opening}
            || $e->get_text ne $text || length(normalize_code($text)) < 3;
        # Right-click paste can briefly leave focus in a context menu.
        return ++$tries < 5 ? 1 : 0 unless $e->has_focus;
        eval {
            $s->refresh unless defined($s->{query}) && $s->{query} eq $text;
            if (@{$s->{matches}}) {
                my $completion = $e->get_completion;
                $completion->complete if $completion;
            }
            1;
        } or warn "JavKT9 paste check: $@";
        return 0;
    });
}

sub choose_exact
{
    my ($self) = @_;
    return unless $self->{matches}[0] && $self->{matches}[0]{exact};
    $self->choose(0);
}

sub choose
{
    my ($self, $index) = @_;
    return unless defined($index) && $index =~ /^\d+$/ && !$self->{opening};
    my $match = $self->{matches}->[$index] or return;
    my ($generation, $query, $source) = @{$self}{qw(generation query source)};
    $self->{opening} = 1;
    # Do not mutate an entry/model while GTK is processing its completion.
    # On the next idle event revalidate the exact row, query and collection.
    Glib::Idle->add(sub {
        eval {
            my ($entry, $panel, $window) = @{$self}{qw(entry panel window)};
            if ($entry && $panel && $window && $self->{generation} == $generation
                && defined($query) && $entry->get_text eq $query)
            {
                $window->_gcjavOpenDuplicateHint($panel, $source, $query, $match);
            }
            1;
        } or warn "JavKT9 duplicate hints navigation: $@";
        $self->{opening} = 0;
        eval { $self->clear } if $self->{generation} == $generation;
        return 0;
    });
}

1;
