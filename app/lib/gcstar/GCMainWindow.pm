package GCMainWindow;

###################################################
#
#  Copyright 2005-2010 Christian Jodar
#  Copyright 2017-2024 Kerenoc
#
#  This file is part of GCstar.
#
#  GCstar is free software; you can redistribute it and/or modify
#  it under the terms of the GNU General Public License as published by
#  the Free Software Foundation; either version 2 of the License, or
#  (at your option) any later version.
#
#  GCstar is distributed in the hope that it will be useful,
#  but WITHOUT ANY WARRANTY; without even the implied warranty of
#  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
#  GNU General Public License for more details.
#
#  You should have received a copy of the GNU General Public License
#  along with GCstar; if not, write to the Free Software
#  Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA 02110-1301, USA
#
###################################################

use strict;
use IO::Socket::INET;
use GCPlugins::GCfilms::GCJavLibrary;
use GCDates;
use utf8;

BEGIN {
  use Glib::Object::Introspection;
  Glib::Object::Introspection->setup(
    basename => 'Gio',
    version => '2.0',
    package => 'Glib::IO');
}

our $mainFrame; # global GCFrame : necessary for some plugins

use Gtk3;

{
    package GCFrame;

    use Glib::Object::Subclass
                Gtk3::Window::
    ;

    @GCFrame::ISA = ('Gtk3::Window');

    # Internal modules
    use GCDialogs;
    use GCPlugins;
    use GCModel;
    use GCGraphicComponents::GCWidgets;
    use GCMenu;
    use GCPanel;
    use GCUtils qw(glob localName);
    use GCOptions;
    use GCStyle;
    use GCBorrowings;
    use GCExtract;
    use GCExport;
    use GCImport;
    use GCSplash;
    use GCLang;
    use GCDisplay;
    use GCData;
    use GCMail;
    use GCBookmarks;
    use GCStats;

    use GCItemsLists::GCTextLists;
    use GCItemsLists::GCImageLists;
    use GCItemsLists::GCLibraryList;
    use GCJavTitleCleanup qw(clean_alternative_title);
    use GCJavExternalOpen ();

    # Pragmas
    use filetest 'access';

    # External modules
    use LWP;
    use URI::Escape;
    use File::Basename;
    use File::Spec;
    use File::Copy;
    use File::Path;
    use File::Find ();
    use IO::Handle;
    use Storable qw(store_fd fd_retrieve);
    use Scalar::Util ();
    use File::Temp qw(tempdir);
    use Encode;
    use Archive::Zip qw(:ERROR_CODES :CONSTANTS);
    use POSIX qw(strftime);
    use JSON::PP ();
    use Fcntl qw(:flock);

    sub showMe
    {
        my $self = shift;

        $self->present;
    }

    # ---------------------------------------------------------------
    # GCJav custom title bar (Windows)
    # ---------------------------------------------------------------
    sub _gcjavReadTitlebarConfig
    {
        my $self = shift;

        my %cfg = (
            enabled => 0,
            accent  => '#5B3FD6',
            text    => '#FFFFFF',
        );

        eval
        {
            my $cfgFile = File::Spec->catfile(dirname(__FILE__), 'GCJavTitlebar.conf');
            if (open(my $fh, '<', $cfgFile))
            {
                while (my $line = <$fh>)
                {
                    $line =~ s/[\r\n]+$//;
                    next if $line =~ /^\s*(?:#|;|$)/;

                    if ($line =~ /^\s*enabled\s*=\s*([01])\s*$/i)
                    {
                        $cfg{enabled} = $1;
                    }
                    elsif ($line =~ /^\s*accent\s*=\s*(#[0-9a-fA-F]{6})\s*$/i)
                    {
                        $cfg{accent} = $1;
                    }
                    elsif ($line =~ /^\s*text\s*=\s*(#[0-9a-fA-F]{6})\s*$/i)
                    {
                        $cfg{text} = $1;
                    }
                }
                close($fh);
            }
        };

        return \%cfg;
    }

    sub _gcjavSetupTitlebar
    {
        my $self = shift;

        # The custom title bar is intended for the Windows GCJav build.
        return if ($^O !~ /(?:win32|cygwin)/i);

        my $cfg = $self->_gcjavReadTitlebarConfig;
        return if !$cfg->{enabled};

        eval
        {
            my $header = Gtk3::HeaderBar->new;
            $header->set_show_close_button(1);
            $header->set_has_subtitle(0);
            $header->set_size_request(-1, 36);
            $header->set_name('GCJavTitleBar');

            my $provider = Gtk3::CssProvider->new;
            my $css = qq{
                #GCJavTitleBar {
                    background-image: none;
                    background-color: $cfg->{accent};
                    color: $cfg->{text};
                    border: 0;
                    box-shadow: none;
                }
                #GCJavTitleBar label {
                    color: $cfg->{text};
                    font-weight: bold;
                }
                #GCJavTitleBar button {
                    background-image: none;
                    background-color: rgba(255,255,255,0.08);
                    color: $cfg->{text};
                    border-color: rgba(255,255,255,0.18);
                }
                #GCJavTitleBar button:hover {
                    background-color: rgba(255,255,255,0.18);
                }
            };
            $provider->load_from_data($css);
            $header->get_style_context->add_provider($provider, 600);

            $self->set_titlebar($header);
            $self->{gcjavHeaderBar} = $header;
            $self->{gcjavTitlebarCssProvider} = $provider;
        };
    }

    # P11.0: a single screen-wide provider colors all GTK3 dialogs as well.
    sub _gcjavSetupModernUI
    {
        my $self = shift;
        require GCJavSkins;
        GCJavSkins::apply($self);
    }

    sub _gcjavAppearance
    {
        my $self = shift;
        require GCJavSkins;
        GCJavSkins::choose($self);
    }

    sub _gcjavSetWindowTitle
    {
        my ($self, $title) = @_;

        $self->set_title($title);
        if ($self->{gcjavHeaderBar})
        {
            $self->{gcjavHeaderBar}->set_title($title);
        }
    }

    sub beforeDestroy
    {
        my $self = shift;

        $self->leave;
        return 1;
    }

    sub savePreferences
    {
        my $self = shift;
        $self->{itemsView}->savePreferences($self->{model}->{preferences})
            if $self->{itemsView} && $self->{model} && $self->{model}->{preferences};
    }

    sub leave
    {
        my $self = shift;

        return if !$self->checkAndSave;

        $self->unmaximize;
        my ($width, $height) = $self->get_size;
        $self->{options}->file('')
            if $self->{options}->noautoload;
        $self->{options}->width($width);
        $self->{options}->height($height);
        $self->{options}->split(
            $self->{gcjavRC3LibraryActive}
                ? ($self->{gcjavRC3ClassicSplit} || 320)
                : $self->{pane}->get_position
        ) if ($self->{pane});
        $self->{options}->listPaneSplit($self->{listPane}->get_position) if ($self->{listPane});

        $self->{options}->save;
        $self->savePreferences;
        $self->{model}->save
            if $self->{model};

        $self->{items}->clean;

        if (($^O !~ /win32/i) && ($self->{searchJob}->{pid}))
        {
            store_fd {type => 'exit'}, $self->{searchJob}->{command};
            my $command = $self->{searchJob}->{command};
            print $command "EXIT\n";
            close $self->{searchJob}->{command};
            close $self->{searchJob}->{data};
            kill 9, $self->{searchJob}->{pid};
            wait;
        }
        $self->{menubar}->save();
        $self->destroy;
    }

    sub deleteCurrentItem
    {
        my $self = shift;

        my $response = 'yes';
        my $confirm = 0;

        if ($self->{options}->confirm)
        {
            my  $dialog = Gtk3::MessageDialog->new($self,
                                                   [qw/modal destroy-with-parent/],
                                                   'question',
                                                   'cancel',
                                                   $self->{items}->{multipleMode} ? $self->{lang}->{RemoveConfirmPlural} :
                                                                                    $self->{lang}->{RemoveConfirm});

            my $delButton = Gtk3::Button->new_from_stock('gtk-delete');
            $delButton->set_can_default(1);
            $dialog->add_action_widget($delButton, 'yes');
            $delButton->show_all;
            $dialog->set_default_response('yes');
            $dialog->set_position('center-on-parent');
            my $check = new Gtk3::CheckButton($self->{lang}->{OptionsDontAsk});
            $dialog->get_content_area->pack_start($check,0,0,5);
            $dialog->get_content_area->pack_start(Gtk3::HSeparator->new,0,0,5);
            $dialog->get_content_area->show_all;
            $response = $dialog->run;
            $confirm = ($check->get_active ? 0 : 1);
            $dialog->destroy;
        }

        if ($response eq 'yes')
        {
            $self->markAsUpdated;
            $self->{items}->removeCurrentItems;
            $self->setNbItems;
            $self->{options}->confirm($confirm);
            if ($self->{itemsView}->{count} eq 0 || $self->{itemsView}->getNbItems eq 0)
            {
                # empty list or no visible items
                 if (scalar @{$self->{filterSearch}->{currentSearch}})
                {
                    # the list is filtered
                    $self->{panel}->hide(1);
                } else {
                    $self->{panel}->hide(0);
                }
            }
        }
    }

    sub newItem
    {
        my ($self, $self2, $noDisplay) = @_;

        $self = $self2 if $self2;

        $self->{menubar}->setCollectionLock(0);

        # Only this newly created, unsaved row is eligible for automatic
        # placeholder cleanup. Never inherit a previous pending identity.
        $self->_gcjavClearPendingDuplicate;
        my $wasDirty = $self->{saveIsNeeded} ? 1 : 0;
        my $beforeCount = scalar @{$self->{items}->{itemArray} || []};
        my $info = $self->{model}->getDefaultValues;
        $self->addItem($info, 1, undef, 1);
        my $idField = $self->{model}->{commonFields}->{id};
        my $newIdx = $self->{items}->{currentItem};
        my $rows = $self->{items}->{itemArray} || [];
        my $newRow = defined($newIdx) && $newIdx == $beforeCount
            && @$rows == $beforeCount + 1 ? $rows->[$newIdx] : undef;
        if (ref($newRow) eq 'HASH' && defined($newRow->{$idField}))
        {
            $self->{gcjavPendingNewId} = $newRow->{$idField};
            $self->{gcjavPendingNewRow} = $newRow;
            Scalar::Util::weaken($self->{gcjavPendingNewRow});
            $self->{gcjavPendingWasDirty} = $wasDirty;
            $self->{gcjavPendingDirtyRevision} = $self->{gcjavDirtyRevision} || 0;
            my $titleField = $self->{model}->{commonFields}->{title};
            $self->{gcjavPendingRowSnapshot} =
                _gcjavDuplicateSnapshot($newRow, $titleField);
            my $panelData = eval { $self->{panel}->getAsHash };
            $self->{gcjavPendingPanelSnapshot} =
                _gcjavDuplicateSnapshot($panelData, $titleField);
            if (defined($titleField) && ref($panelData) eq 'HASH')
            {
                $self->{gcjavPendingRowTitle} = $newRow->{$titleField};
                $self->{gcjavPendingPanelTitle} = $panelData->{$titleField};
            }
        }

        $self->displayInWindow(undef, 'item', 1)
            if $self->{panel}->isReadOnly && !$noDisplay;
    }

    sub selectAll
    {
        my $self = shift;

        $self->{itemsView}->selectAll;
    }

    sub duplicateItem
    {
        my ($self, $self2) = @_;

        $self = $self2 if $self2;

        my @added;
        my $indexes = $self->{itemsView}->getCurrentItems;
        foreach my $idx(@$indexes)
        {
            my $newItem = Storable::dclone(($self->{items}->getItemsListFiltered)->[$idx]);
            # Duplicate all the managed pictures
            foreach (@{$self->{model}->{managedImages}})
            {
                (my $origPic = $newItem->{$_}) =~ /^(.*)(\.[^\.]*)$/;
                next if !$origPic;
                my ($base, $suffix) = ($1, $2);
                my $newPic;
                my $count = 0;
                $count++ while (-e ($newPic = localName($base.'_'.$count.$suffix)));
                copy(localName($origPic),$newPic);
                $self->{items}->markToBeAdded($newPic);
                $newItem->{$_} = $newPic;
            }
            push @added, $newItem;
        }

        foreach my $info(@added)
        {
            $self->addItem($info, 1);
        }
    }

    sub loadUrl
    {
        my ($self, $url, $existing) = @_;

        my $baseUrl;
        my $plugin;

        foreach (values %{$self->{model}->getAllPlugins})
        {
            ($baseUrl = $_->getItemUrl) =~ s/https?:\/\/(w{3})?//;
            $plugin = $_;

            last if ((($baseUrl) && ($url =~ m/$baseUrl/))
                    && (($plugin->testURL($url)) || (!$plugin->needsLanguageTest())));
        }

        return unless $url =~ m/$baseUrl/;
        $self->setWaitCursor($self->{lang}->{StatusGetInfo});

        # Create a new item if we're not wanting to update the existing one
        $self->newItem
            if (!$existing);
        $plugin->{bigPics} = $self->{options}->bigPics;
        $plugin->{curInfo} = {};
        $plugin->{urlField} = $self->{model}->{commonFields}->{url};
        $plugin->{bigPics} = $self->{options}->bigPics;
        my $info = $plugin->loadUrls($url);
        $self->restoreCursor;
        return if ! $info;

        # 0.9.9.1: limpiar solo el codigo repetido en metadatos de JavLibrary.
        # No se alteran fichas que ya estan guardadas en el catalogo.
        if (ref($plugin) =~ /GCPluginJavLibrary/ && ref($info) eq 'HASH'
            && exists $info->{original})
        {
            my $titleField = $self->{model}->{commonFields}->{title} || 'title';
            $info->{original} = clean_alternative_title(
                $info->{$titleField}, $info->{original});
        }

        if ($existing)
        {
            # We only want to update blank fields during the refresh
            foreach my $field (keys(%{$info}))
            {
                # Loop through fields returned and check if they were previously blank
                # or an empty array. Only exception is the press rating field,
                # which we'll always want to update
                if ((($self->{panel}->$field) && ($field ne 'ratingpress'))
                        && !((ref($self->{panel}->$field)) && ( @{$self->{panel}->$field} == 0)))
                {
                    # Ignore field
                    $info->{$field} =  $self->{ignoreString};
                }
            }

        }

        $self->addItem($info, 0);
    }

    sub refreshItemForPanel
    {
        my ($self, $panel, $url) = @_;

        $self->{previousPanel} = $self->{panel};
        $self->{panel} = $panel;

        # Clear the ## part off the end of stored urls
        $url =~ s/#.*$//;

        # Fetch information from the stored url
        $self->loadUrl($url, 1);

        $self->{panel} = $self->{previousPanel} if ($panel);
        delete $self->{previousPanel};
    }

    sub searchItemForPanel
    {
        my ($self, $panel, $pluginType) = @_;

        if ($panel)
        {
            $self->{previousPanel} = $self->{panel};
            $self->{panel} = $panel;
        }
        my $query;
        my $field;
        my %queries;
        foreach (@{$self->{model}->getSearchFields})
        {
            $queries{$_} = $self->{panel}->getValue($_);
            if (!$query)
            {
                $query = $queries{$_};
                $field = $_;
            }
        }
        # The title widget is also the search input. Remember the last
        # saved title for this exact main-panel row before a lookup.
        local $self->{gcjavSavedSearch} =
            ($field && $field eq $self->{model}->{commonFields}->{title})
            ? $self->_gcjavSavedSearchContext($query) : undef;
        $self->searchItem($query, $pluginType, 0, $field, \%queries);
        $self->{panel} = $self->{previousPanel} if ($panel);
        delete $self->{previousPanel};
    }

    sub searchItem
    {
        my ($self, $query, $pluginType, $currentPlugin, $searchField, $queries) = @_;

        # Search for information on websites thanks to plugins

        # This will contain the plugin that should be used to fetch the information
        my $plugin;
        # When information are previewed, they are stored in this map to avoid getting twice
        # the same information. The key is the index in the list of results.
        $self->{previewCache} = {};

        # Fetch mode, if not forced take it from prefs
        $pluginType=$self->{model}->{preferences}->plugin if !$pluginType;

        # Reject a repeated code before contacting the metadata provider,
        # both for a new placeholder and for a saved main-panel row.
        delete @{$self}{qw(gcjavDuplicateApprovedCode gcjavSavedDuplicateApproval)};
        local $self->{gcjavSavedSearch} =
            $pluginType eq 'gcjav' ? $self->{gcjavSavedSearch} : undef;
        if ($pluginType eq 'gcjav' && defined($query) && !ref($query)
            && ($self->_gcjavPendingDuplicateRow || $self->_gcjavValidSavedSearch))
        {
            my $titleField = $self->{model}->{commonFields}->{title};
            if ($titleField)
            {
                return if !$self->_gcjavConfirmDuplicate({$titleField => $query}, 1, 1);
            }
        }

        # GCJav: one provider only.
        if ($pluginType eq 'gcjav')
        {
            warn "GCJav: search engine gcjav query=".(defined($query) ? $query : '<undef>')."
";
            eval {
                require GCPlugins::GCfilms::GCJavLibrary;
                $plugin = GCPlugins::GCfilms::GCPluginJavLibrary->new();
            };
            if ($@ || !$plugin)
            {
                warn "GCJav: ERROR cargando GCJavLibrary: $@
";
                my $dialog = Gtk3::MessageDialog->new($self,
                    [qw/modal destroy-with-parent/], 'error', 'ok',
                    "GCJav no pudo cargar JavLibrary.

$@");
                $dialog->run;
                $dialog->destroy;
                return;
            }
            # Keep it on the window too because some downstream GCstar code
            # consults $self->{plugin} after this branch.
            $self->{plugin} = $plugin;
        }
        # Many sites per field
        elsif ($pluginType eq 'multiperfield')
        {
            my $whenMultiple='Ask';
            my $info=$self->searchItemInfoWithPluginList($query, $whenMultiple, $currentPlugin, $searchField, $queries);
            $self->addItem($info, 0);
            return;
        }
        # Many sites
        elsif ($pluginType eq 'multi')
        {
            # Here we get the next plugin in the list if the user set a list
            my $pluginName = $self->getDialog('MultiSite')->getPlugin($currentPlugin);
            $plugin = $self->{model}->getPlugin($pluginName);
            if (!$plugin)
            {
                my $dialog = Gtk3::MessageDialog->new($self,
                                                       [qw/modal destroy-with-parent/],
                                                       'error',
                                                       'ok',
                                                       $self->{lang}->{MultiSiteEmptyError});

                $dialog->set_position('center-on-parent');
                my $response = $dialog->run;
                $dialog->destroy;
                return;
            }
        }
        # Ask (within in a specific list)
        elsif ($pluginType eq 'multiask')
        {
            # Display the list of plugins to use
            $self->getDialog('PluginsAsk')->setModel($self->{model},
                                                     $self->{model}->{preferences}->multisite);
            $self->getDialog('PluginsAsk')->query($query, $searchField, $queries);
            $self->getDialog('PluginsAsk')->show;
            $plugin = $self->getDialog('PluginsAsk')->plugin;
            return if !$plugin;
            ($query, $searchField) = $self->getDialog('PluginsAsk')->query;
        }
        # Ask (All sites)
        # Also activated if forced by user (e.g. if a search returned no result)
        elsif ($pluginType eq 'ask' || ! $self->{plugin})
        {
            $self->getDialog('Plugins')->query($query, $searchField, $queries);
            $self->getDialog('Plugins')->show;
            $plugin = $self->getDialog('Plugins')->plugin;
            return if !$plugin;
            ($query, $searchField) = $self->getDialog('Plugins')->query;
        }
        # Explicit plugin
        else
        {
            $plugin = $self->{plugin};
        }
        # index of next plugin to try
        my $idxPlugin = -1;
        # Loop through search/select routine for plugin's desired number of passes
        for (my $pass = 1; $pass <= $plugin->getNumberPasses; $pass++)
        {
            # Force values of query and search field if they are incompatible with current plugin
            my $compatible = 1;
            $compatible = grep /^$searchField$/, @{$plugin->getSearchFieldsArray}
                if $searchField;
            if (!$compatible)
            {
                # If it is not, we use the 1st compatible one
                $searchField = $plugin->getSearchFieldsArray->[0];
                $query = $queries->{$searchField};
            }

            # If the search cannot be stopped
            if (! $self->{options}->searchStop)
            {
                # Title to search
                $query = $query->[0] if (ref($query) eq 'ARRAY'); # 1st value if array
                $query = $query->[0] if (ref($query) eq 'ARRAY'); # or array of arrays
                $plugin->{title} = $query;
                $plugin->{pass} = $pass;
                # Type set to load means a search on the website
                $plugin->{type} = 'load';
                $plugin->{urlField} = $self->{model}->{commonFields}->{url};
                $plugin->{bigPics} = $self->{options}->bigPics;
                $plugin->{searchField} = $searchField;
                $plugin->{nextUrl} = "" if ($pass == 1);

                $self->setWaitCursor($self->{lang}->{StatusSearch}.' ('.$plugin->getName.')');
                # Perform the load
                $plugin->load;
                $self->restoreCursor;
            }
            else
            {
                # Prepare the information for search
                # Nearly the same as the ones set directly on plugin when search cannot be stopped
                my $info = {
                                name => $plugin->getName,
                                model => $self->{model}->getName,
                                proxy => $self->{options}->proxy,
                                cookieJar => $self->{options}->cookieJar,
                                cacheWeb => $self->{options}->cacheWeb,
                                query => $query,
                                field => $searchField,
                                type  => 'load',
                                urlField => $self->{model}->{commonFields}->{url},
                                bigPics => $self->{options}->bigPics,
                                pass => $pass,
                                nextUrl => $plugin->{nextUrl},
                                data => $plugin->{data}         # allow data to be shared between passes
                           };
                # Send the information to the other process that will perform the actual search
                store_fd $info, $self->{searchJob}->{command};
                my $getInfo = 0;
                # Dialog with progress bar and cancel button
                my $dialog = Gtk3::MessageDialog->new($self,
                                                        [qw/modal destroy-with-parent/],
                                                        'info',
                                                        'cancel',
                                                        $self->{lang}->{StatusSearch} . "\n" . $plugin->getName);

                my $progress = new Gtk3::ProgressBar;
                $dialog->get_content_area->pack_start($progress,1,1,10);
                $progress->set_pulse_step(0.05);
                $progress->show_all;
                my $pulseTimeout = Glib::Timeout->add(50 , sub {
                    # $getInfo will be set by the watcher that looks for data from the other process
                    return 0 if $getInfo;
                    $progress->pulse;
                    return 1;
                });

                # If there is already something in the pipe...
                my $rin = '';
                vec($rin,fileno($self->{searchJob}->{data}),1) = 1;
                if (select($rin,undef,undef,0.01))
                {
                    # ... We just get it to empty the pipe
                    my $trash = fd_retrieve($self->{searchJob}->{data});
                }
                # Monitor the pipe from process
                my $watch = Glib::IO->add_watch(fileno($self->{searchJob}->{data}),
                                    'in',
                                    sub {
                                        return if !$dialog;
                                        # Close the dialog window
                                        $dialog->response('cancel');
                                        # Set variable to indicate we got some data
                                        $getInfo = 1;
                                        return 0;
                                     });

                $dialog->set_position('center-on-parent');
                # It will run until we get some information, or the user press cancel
                $dialog->run if !$getInfo;
                # Stop everything
                Glib::Source->remove($watch);
                Glib::Source->remove($pulseTimeout);
                $dialog->destroy;
                my $command = $self->{searchJob}->{command};
                # Did we get something?
                if ($getInfo)
                {
                    # Then we read the data from pipe
                    $plugin = fd_retrieve($self->{searchJob}->{data});
                    # And we inform the process we got it
                    print $command "OK\n";
                }
                else
                {
                    # Tell the process the information is no more required
                    print $command "STOP\n";
                    return;
                }
            }

            # Get the number of retrieved items
            my $itemNumber = $plugin->getItemsNumber();
            $self->{defaultPictureSuffix} = $plugin->getDefaultPictureSuffix;

            # If there is none, we will use next plugin ('multi' mode) or ask the user
            # to select another one
            if ($itemNumber == 0)
            {
                my $force = 0;
                my $idx = 0;
                if (($pluginType eq 'multi') && (($currentPlugin + 1) < $self->getDialog('MultiSite')->getPluginsNumber))
                {
                    $idx = $currentPlugin + 1;
                }
                else
                {
                    # RC2: the JavLibrary-only mode has no alternate provider.
                    # A missing title is not a reason to open the legacy
                    # provider selector (which can be confusing or unusable).
                    if ($pluginType eq 'gcjav')
                    {
                        my $requested = defined($query) && ref($query) ne 'ARRAY'
                                      ? $query : ($plugin->{title} || '');
                        my $dialog = Gtk3::MessageDialog->new(
                            $self, [qw/modal destroy-with-parent/],
                            'warning', 'ok',
                            "No se encontraron resultados en JavLibrary para: $requested\n\n".
                            "Verifica el codigo (letras, numeros y guiones) e intenta nuevamente.\n".
                            "Si el codigo es correcto, es posible que JavLibrary no lo tenga disponible."
                        );
                        $dialog->set_position('center-on-parent');
                        $dialog->run;
                        $dialog->destroy;
                        return;
                    }
                    my  $dialog = Gtk3::MessageDialog->new($self,
                                                           [qw/modal destroy-with-parent/],
                                                           'error',
                                                           'yes-no',
                                                           $self->{lang}->{NoItemFound});

                    $dialog->set_position('center-on-parent');
                    my $response = $dialog->run;
                    $dialog->destroy;
                    return if $response ne 'yes';
                    $pluginType = 'ask';
                }
                # Call the same method again with new plugin
                $idxPlugin = $idx;
                # Break the loop for multipass plugin
                last;
            }
            # Just one item, directly fetch its information
            elsif ($itemNumber == 1)
            {
                if ($pass == $plugin->getNumberPasses)
                {
                    # Final pass, so grab item info
                    $self->downloadItemInfoFromPlugin($plugin, 0);
                }
                else
                {
                    # Still have more passes to do, find the next url to parse
                    my @items = $plugin->getItems();
                    $plugin->{nextUrl} = $items[0]->{nextUrl};
                }
            }
            else
            {
                # Should we display the Next button to perform the search on the next website?
                my $withNext = 0;
                $withNext = 1 if ($pluginType eq 'multi') && (($currentPlugin + 1) < $self->getDialog('MultiSite')->getPluginsNumber);

                # Get an array with all the results
                my @items = $plugin->getItems();
                # Dialog that will contain them
                my $resultsDialog = $self->getDialog('Results');
                $resultsDialog->setModel($self->{model}, $self->{model}->{fieldsInfo});
                $resultsDialog->setMultipleSelection($pass == $plugin->getNumberPasses);
                $resultsDialog->setWithNext($withNext);
                $resultsDialog->setSearchPlugin($plugin);
                $resultsDialog->setList('', @items);
                my $next = $resultsDialog->show;
                # If the user selected one of the results
                if ($resultsDialog->{validated})
                {
                    if ($pass == $plugin->getNumberPasses)
                    {
                        # Final pass, so grab item information
                        my $indexes = $resultsDialog->getItemsIndexes;
                        # Fetch the information from the website
                        $self->downloadItemInfoFromPlugin($plugin, $indexes->[0]);
                        # If more than one were selected, other items are automatically created
                        # and their information fetched
                        $self->updateSelectedItemInfoFromGivenPanelAndSelect($self->{panel});
                        if (scalar(@$indexes) > 1)
                        {
                            shift @$indexes;
                            foreach my $idx(@$indexes)
                            {
                                $self->newItem(undef, 0);
                                $self->downloadItemInfoFromPlugin($plugin, $idx);
                                $self->updateSelectedItemInfoFromGivenPanelAndSelect($self->{panel});
                            }
                        }
                    }
                    else
                    {
                        # More passes to do, so find next url to parse
                        # TODO - make sure we stop users from selecting more than one item
                        # on anything but the last pass. At the moment this will ignore
                        # everything but the first item selected
                        my $indexes = $resultsDialog->getItemsIndexes;
                        $plugin->{nextUrl} = @items[$indexes->[0]]->{nextUrl};
                    }
                }
                # If the user pressed Next button, call the same method again with next plugin
                elsif ($next)
                {
                    $idxPlugin = $currentPlugin + 1;
                    # break the loop for multipass plugin
                    last;
                }
            }
        }
        if ($idxPlugin != -1)
        {
            # trying another site
            $self->searchItem($query, $pluginType, $idxPlugin, $searchField, $queries);
        }
    }

    sub searchItemInfoWithPluginList
    {
        my ($self, $query, $whenMultiple, $currentPlugin, $searchField, $queries, $otherSourcesNames,$otherSources) = @_;

        # Search for information on websites thanks to plugins
        # Get info for each fields in the priority asked by $pluginListOrderPerField

        # Get the list of fields and plugin
        my $myHelperSourcesPerField=$self->getDialog('MultiSitePerField');
        $myHelperSourcesPerField->setModel($self->{model});
        my $otherSourcesMenu;
        $otherSourcesMenu=map { value=>$_,displayed =>$otherSourcesNames->{$_} }, keys %$otherSourcesNames if ($otherSourcesNames);
        $myHelperSourcesPerField->setSourceList(1, $otherSourcesMenu);

        $myHelperSourcesPerField->resetCurrentFetchingStatus;
        my $infoPerPlugin={};
        PLUGIN: while(1){
            # This will contain the plugin that should be used to fetch the information
            my $pluginName=$myHelperSourcesPerField->getNextSourceNeeded;
            last PLUGIN unless ($pluginName);
            if(grep /$pluginName/, keys %$otherSources)
            {
                $infoPerPlugin->{$pluginName}=$otherSources->{$pluginName};
            }
            else
            {
                my $plugin=$myHelperSourcesPerField->getPlugin($pluginName);
                # Now we have the plugin to use
                $infoPerPlugin->{$pluginName} = $self->searchOneItemInfoWithPlugin($query, $whenMultiple, $plugin, $searchField, $queries);
            }
            # TODO update the query to avoid re asking if multiple results for next plugin i.e. add info from fetched data to the query

            # Update fields fetched with this plugin
            $myHelperSourcesPerField->doneWithSourceName($pluginName,$infoPerPlugin->{$pluginName});
        }
        my $info=$myHelperSourcesPerField->joinInfo($infoPerPlugin);
        # TODO manage multiple url, for instance we throw them
        return $info;
    }

    sub searchOneItemInfoWithPlugin
    {
        my ($self, $query, $whenMultiple, $plugin, $searchField, $queries) = @_;

        # Search for information on websites thanks to plugins
        # Return $info

        # When information are previewed, they are stored in this map to avoid getting twice
        # the same information. The key is the index in the list of results.
        $self->{previewCache} = {};
        my $info={};
        # Loop through search/select routine for plugin's desired number of passes
        for (my $pass = 1; $pass <= $plugin->getNumberPasses; $pass++)
        {
            # Force values of query and search field if they are incompatible with current plugin
            my $compatible = grep /^$searchField$/, @{$plugin->getSearchFieldsArray};
            if (!$compatible)
            {
                # If it is not, we use the 1st compatible one
                $searchField = $plugin->getSearchFieldsArray->[0];
                $query = $queries->{$searchField};
            }

            # If the search cannot be stopped
            if (! $self->{options}->searchStop)
            {
                # Title to search
                $plugin->{title} = $query;
                $plugin->{pass} = $pass;
                # Type set to load means a search on the website
                $plugin->{type} = 'load';
                $plugin->{urlField} = $self->{model}->{commonFields}->{url};
                $plugin->{bigPics} = $self->{options}->bigPics;
                $plugin->{searchField} = $searchField;
                $plugin->{nextUrl} = "" if ($pass == 1);

                $self->setWaitCursor($self->{lang}->{StatusSearch}.' ('.$plugin->getName.')');
                # Perform the load
                $plugin->load;
                $self->restoreCursor;
            }
            else
            {
                # Prepare the information for search
                # Nearly the same as the ones set directly on plugin when search cannot be stopped
                my $info = {
                                name => $plugin->getName,
                                model => $self->{model}->getName,
                                proxy => $self->{options}->proxy,
                                cookieJar => $self->{options}->cookieJar,
                                cacheWeb => $self->{options}->cacheWeb,
                                query => $query,
                                field => $searchField,
                                type  => 'load',
                                urlField => $self->{model}->{commonFields}->{url},
                                bigPics => $self->{options}->bigPics,
                                pass => $pass,
                                nextUrl => $plugin->{nextUrl},
                                data => $plugin->{data}         # allow data to be shared between passes
                           };
                # Send the information to the other process that will perform the actual search
                store_fd $info, $self->{searchJob}->{command};
                my $getInfo = 0;
                # Dialog with progress bar and cancel button
                my $dialog = Gtk3::MessageDialog->new($self,
                                                        [qw/modal destroy-with-parent/],
                                                        'info',
                                                        'cancel',
                                                        $self->{lang}->{StatusSearch} . "\n" . $plugin->getName);

                my $progress = new Gtk3::ProgressBar;
                $dialog->get_content_area->pack_start($progress,1,1,10);
                $progress->set_pulse_step(0.05);
                $progress->show_all;
                my $pulseTimeout = Glib::Timeout->add(50 , sub {
                    # $getInfo will be set by the watcher that looks for data from the other process
                    return 0 if $getInfo;
                    $progress->pulse;
                    return 1;
                });

                # If there is already something in the pipe...
                my $rin = '';
                vec($rin,fileno($self->{searchJob}->{data}),1) = 1;
                if (select($rin,undef,undef,0.01))
                {
                    # ... We just get it to empty the pipe
                    my $trash = fd_retrieve($self->{searchJob}->{data});
                }
                # Monitor the pipe from process
                my $watch = Glib::IO->add_watch(fileno($self->{searchJob}->{data}),
                                    'in',
                                    sub {
                                        return if !$dialog;
                                        # Close the dialog window
                                        $dialog->response('cancel');
                                        # Set variable to indicate we got some data
                                        $getInfo = 1;
                                        return 0;
                                     });

                $dialog->set_position('center-on-parent');
                # It will run until we get some information, or the user press cancel
                $dialog->run if !$getInfo;
                # Stop everything
                Glib::Source->remove($watch);
                Glib::Source->remove($pulseTimeout);
                $dialog->destroy;
                my $command = $self->{searchJob}->{command};
                # Did we get something?
                if ($getInfo)
                {
                    # Then we read the data from pipe
                    $plugin = fd_retrieve($self->{searchJob}->{data});
                    # And we inform the process we got it
                    print $command "OK\n";
                }
                else
                {
                    # Tell the process the information is no more required
                    print $command "STOP\n";
                    return;
                }
            }

            # Get the number of retrieved items
            my $itemNumber = $plugin->getItemsNumber();
            $self->{defaultPictureSuffix} = $plugin->getDefaultPictureSuffix;
            # If there is none, we will use next plugin ('multi' mode) or ask the user
            # to select another one
            if ($itemNumber == 0)
            {
                # TODO : check this case
            }
            # Just one item, directly fetch its information
            elsif ($itemNumber == 1 || $whenMultiple eq 'TakeFirst')
            {
                if ($pass == $plugin->getNumberPasses)
                {
                    # Final pass, so grab item info
                    $info=$self->fetchItemInfoFromPlugin($plugin, 0);
                }
                else
                {
                    # Still have more passes to do, find the next url to parse
                    my @items = $plugin->getItems();
                    $plugin->{nextUrl} = $items[0]->{nextUrl};
                }
            }
            else
            {
                if($whenMultiple eq 'Ask')
                {
                    # Get an array with all the results
                    my @items = $plugin->getItems();
                    # Dialog that will contain them
                    my $resultsDialog = $self->getDialog('Results');
                    $resultsDialog->setModel($self->{model}, $self->{model}->{fieldsInfo});
                    $resultsDialog->setMultipleSelection(0);
                    $resultsDialog->setWithNext(0);
                    $resultsDialog->setSearchPlugin($plugin);
                    $resultsDialog->setList('', @items);
                    my $next = $resultsDialog->show;
                    # If the user selected one of the results
                    if ($resultsDialog->{validated})
                    {
                        if ($pass == $plugin->getNumberPasses)
                        {
                            # Final pass, so grab item information
                            my $indexes = $resultsDialog->getItemsIndexes;
                            # Fetch the information from the website
                            $info=$self->fetchItemInfoFromPlugin($plugin, $indexes->[0]);
                        }
                        else
                        {
                            # More passes to do, so find next url to parse
                            my $indexes = $resultsDialog->getItemsIndexes;
                            $plugin->{nextUrl} = @items[$indexes->[0]]->{nextUrl};
                        }
                    }
                }
            }
        }
        return $info;
    }

    sub fetchItemInfoFromPlugin
    {
        my ($self, $plugin, $idx) = @_;

        my $info;

        # Gets from cache if we already previewed it
        if ($self->{previewCache}->{$idx})
        {
            $info = $self->{previewCache}->{$idx};
        }
        else
        {
            # Tell the plugin what we want
            $plugin->{wantedIdx} = $idx;
            $plugin->{type} = 'info';

            if (! $self->{options}->searchStop)
            {
                $self->setWaitCursor($self->{lang}->{StatusGetInfo});
                # Fetch the information
                $info = $plugin->getItemInfo;
                $self->restoreCursor;
            }
            else
            {
                # Send directly the plugin to the other process
                store_fd $plugin, $self->{searchJob}->{command};
                # Indicates if something was returned by plugin
                my $getInfo = 0;
                my $dialogGet = Gtk3::MessageDialog->new($self,
                                                        [qw/modal destroy-with-parent/],
                                                        'info',
                                                        'cancel',
                                                        $self->{lang}->{StatusGetInfo});

                my $progress = new Gtk3::ProgressBar;
                $dialogGet->get_content_area->pack_start($progress,1,1,10);
                $progress->set_pulse_step(0.05);
                $progress->show_all;
                my $pulseTimeout = Glib::Timeout->add(50 , sub {
                    # $getInfo will be set by the watcher that looks for data from the other process
                    return 0 if $getInfo;
                    $progress->pulse;
                    return 1;
                });

                # Monitor the pipe from process
                my $watch = Glib::IO->add_watch(fileno($self->{searchJob}->{data}),
                                    'in',
                                    sub {
                                        return if !$dialogGet;
                                        $dialogGet->response('cancel');
                                        # Set the flag when we got something
                                        $getInfo = 1;
                                        return 0;
                                    });

                $dialogGet->set_position('center-on-parent');
                # It will run until we get some information, or the user press cancel
                $dialogGet->run if !$getInfo;
                # Stop everything
                Glib::Source->remove($watch);
                Glib::Source->remove($pulseTimeout);
                $dialogGet->destroy;
                my $command = $self->{searchJob}->{command};
                # Did we get something?
                if ($getInfo)
                {
                    # Then we read the data from pipe
                    $info = fd_retrieve($self->{searchJob}->{data});
                    # And we inform the process we got it
                    print $command "OK\n";
                }
                else
                {
                    # Tell the process the information is no more required
                    print $command "STOP\n";
                }
            }
        }
        return $info;
    }

    sub downloadItemInfoFromPlugin
    {
        my ($self, $plugin, $idx, $withPreview) = @_;

        my $info;

        # Gets from cache if we already previewed it
        if ($self->{previewCache}->{$idx})
        {
            $info = $self->{previewCache}->{$idx};
        }
        else
        {
            # Tell the plugin what we want
            $plugin->{wantedIdx} = $idx;
            $plugin->{type} = 'info';

            if (! $self->{options}->searchStop)
            {
                $self->setWaitCursor($self->{lang}->{StatusGetInfo});
                # Fetch the information
                $info = $plugin->getItemInfo;
                $self->restoreCursor;
            }
            else
            {
                # Send directly the plugin to the other process
                store_fd $plugin, $self->{searchJob}->{command};
                # Indicates if something was returned by plugin
                my $getInfo = 0;
                my $dialogGet = Gtk3::MessageDialog->new($self,
                                                        [qw/modal destroy-with-parent/],
                                                        'info',
                                                        'cancel',
                                                        $self->{lang}->{StatusGetInfo});

                my $progress = new Gtk3::ProgressBar;
                $dialogGet->get_content_area->pack_start($progress,1,1,10);
                $progress->set_pulse_step(0.05);
                $progress->show_all;
                my $pulseTimeout = Glib::Timeout->add(50 , sub {
                    # $getInfo will be set by the watcher that looks for data from the other process
                    return 0 if $getInfo;
                    $progress->pulse;
                    return 1;
                });

                # Monitor the pipe from process
                my $watch = Glib::IO->add_watch(fileno($self->{searchJob}->{data}),
                                    'in',
                                    sub {
                                        return if !$dialogGet;
                                        $dialogGet->response('cancel');
                                        # Set the flag when we got something
                                        $getInfo = 1;
                                        return 0;
                                    });

                $dialogGet->set_position('center-on-parent');
                # It will run until we get some information, or the user press cancel
                $dialogGet->run if !$getInfo;
                # Stop everything
                Glib::Source->remove($watch);
                Glib::Source->remove($pulseTimeout);
                $dialogGet->destroy;
                my $command = $self->{searchJob}->{command};
                # Did we get something?
                if ($getInfo)
                {
                    # Then we read the data from pipe
                    $info = fd_retrieve($self->{searchJob}->{data});
                    # And we inform the process we got it
                    print $command "OK\n";
                }
                else
                {
                    # Tell the process the information is no more required
                    print $command "STOP\n";
                    return;
                }
            }
        }

        # 0.9.9.1: el titulo alternativo importado no debe repetir el ID.
        # Se conserva el dato si no coincide exactamente con el codigo principal.
        if (ref($plugin) =~ /GCPluginJavLibrary/ && ref($info) eq 'HASH'
            && exists $info->{original})
        {
            my $titleField = $self->{model}->{commonFields}->{title} || 'title';
            $info->{original} = clean_alternative_title(
                $info->{$titleField}, $info->{original});
        }

        # If we are doing a preview instead of really fetching the data
        if ($withPreview)
        {
            # Stores in cache
            $self->{previewCache}->{$idx} = $info;
            $self->getDialog('ImportFields')->info($info);
            $self->getDialog('ImportFields')->setReadOnly(1);
            $self->getDialog('ImportFields')->show;
        }
        else
        {
            # If user want to select the fields to fetch
            if ($self->{options}->askImport)
            {
                $self->getDialog('ImportFields')->info($info);
                $self->getDialog('ImportFields')->setReadOnly(0);
                return if ! $self->getDialog('ImportFields')->show;
                $info = $self->getDialog('ImportFields')->info;
            }
            # RC2: before importing JavLibrary data into the current panel,
            # check the catalog for the same movie code. Do not overwrite the
            # current form unless the user explicitly chooses to proceed.
            if ($plugin && ref($plugin) =~ /GCPluginJavLibrary/
                && !$self->_gcjavConfirmDuplicate($info, 1))
            {
                return;
            }
            # Set the information (2nd parameter set to 0 means no item creation).
            $self->addItem($info, 0);
            $self->_gcjavClearPendingDuplicate;
        }
    }

    sub checkDefaultImage
    {
        my $self = shift;

        my $previous = $self->{defaultImage};
        my $specific = $self->{items}->getInformation->{defaultImage};
        if ($specific && (-f localName($specific)))
        {
            $self->{defaultImage} = $specific;
        }
        elsif (-f $self->{model}->{defaultImage})
        {
            $self->{defaultImage} = $self->{model}->{defaultImage};
        }
        else
        {
            if (-f localName($self->{logosDir}.'no.png'))
            {
                $self->{defaultImage} = $self->{logosDir}.'no.png';
            }
            else
            {
                $self->{defaultImage} = $ENV{GCS_SHARE_DIR}.'/no.jpg';
            }
        }
        $self->setItemsList
            if !$self->{initializing} && $self->{itemsView} && ($previous ne $self->{defaultImage});
    }

    sub getImagesDir
    {
        my $self = shift;

        my $imagesDir = '';
        $imagesDir = $self->{items}->getInformation->{images}
            if $self->{items};
        my $i = 0;
        #We use the global one if none exists in the collection
        $imagesDir ||= $self->{options}->images;
        if ($self->{options}->file)
        {
            $imagesDir =~ s/^(%WORKING_DIR%|\.)/dirname($self->{options}->file)/e;
            $imagesDir =~ s/%FILE_BASE%/basename($self->{options}->file,  '.gcs')/e;
        }
        else
        {
            # If value contains one of the variables and we don't have a directory name
            # we store everything in the temporary directory
            $imagesDir = $self->{tmpImageDir}
                if ($imagesDir =~ m/^(%WORKING_DIR%|\.)/)
                || ($imagesDir =~ m/%FILE_BASE%/);
        }

        return GCUtils::pathToUnix($imagesDir);
    }

    sub getUniqueImageFileName
    {
        my ($self, $suffix, $itemTitle, $imagesDir) = @_;

        # If none specified, we use the default one
        $imagesDir ||= $self->getImagesDir;
        $imagesDir =~ s+([^/])$+$1/+;
        my $imagePrefix;
        if ($self->{options}->useTitleForPics)
        {
            $imagePrefix = GCUtils::getSafeFileName($itemTitle);
            $imagePrefix .= '_';
        }
        else
        {
            $imagePrefix = $self->{imagePrefix};
        }


        if ( ! -e localName($imagesDir))
        {
            mkdir(localName($imagesDir));
        }

        # limit length of file name for portability
        $imagePrefix = substr $imagePrefix, 0, 120;
        my $filePrefix = $imagesDir.$imagePrefix;
        my @tmp_filenames;
        @tmp_filenames = glob $filePrefix.'*.*';
        my $sysPrefix = $filePrefix;
        $sysPrefix =~ s/\\/\\\\/g if ($^O =~ /win32/i);
        my @numbers = sort {$b <=> $a} map {
            /$sysPrefix([0-9]*)\./ && $1;
        } @tmp_filenames;
        my $mostRecent = $numbers[0] || 0;

        my $picture = $filePrefix.$mostRecent.$suffix;

        while (-e localName($picture))
        {
            $mostRecent++;
            $picture = $filePrefix.$mostRecent.$suffix;
        }
        return $picture;
    }

    sub isManagedPicture
    {
        my ($self, $pic) = @_;

        my $file = GCUtils::getDisplayedImage($pic, '', $self->{options}->file);
        my $imagePrefix = $self->{imagePrefix};
        my $imageDir = $self->getImagesDir;
        if (($file =~ /(\/|\\)$imagePrefix[0-9]*\./)
         && ($file =~ m|^\Q$imageDir\E|))
        {
            return $file;
        }
        else
        {
            return 0;
        }
    }

    sub checkPictureToBeRemoved
    {
        my ($self, $pic) = @_;

        if (my $file = $self->isManagedPicture($pic))
        {
            $self->{items}->markToBeRemoved($file);
        }
    }

    # RC2: normalize movie product codes for duplicate detection.
    sub _gcjavNormalizedMovieCode
    {
        my ($code) = @_;
        return '' if !defined($code);
        $code = uc($code);
        $code =~ s/[^A-Z0-9]//g;
        return $code;
    }

    # Pending state belongs to a specific unsaved row, never to a numeric
    # ID that can be reused after saving, reopening or changing collections.
    sub _gcjavClearPendingDuplicate
    {
        my ($self) = @_;
        delete @{$self}{qw(gcjavPendingNewId gcjavPendingNewRow
            gcjavPendingWasDirty gcjavPendingDirtyRevision
            gcjavPendingRowSnapshot gcjavPendingPanelSnapshot
            gcjavPendingRowTitle gcjavPendingPanelTitle
            gcjavDuplicateApprovedCode gcjavSavedDuplicateApproval)};
    }

    sub _gcjavPendingDuplicateRow
    {
        my ($self) = @_;
        return undef unless $self->{saveIsNeeded}
            && defined($self->{gcjavPendingNewId})
            && ref($self->{gcjavPendingNewRow}) eq 'HASH';
        my $idx = $self->{items}->{currentItem};
        return undef unless defined($idx) && $idx >= 0;
        my $row = $self->{items}->{itemArray}->[$idx];
        my $idField = $self->{model}->{commonFields}->{id};
        return undef unless $idField && ref($row) eq 'HASH'
            && Scalar::Util::refaddr($row)
                == Scalar::Util::refaddr($self->{gcjavPendingNewRow})
            && defined($row->{$idField})
            && $row->{$idField} eq $self->{gcjavPendingNewId};
        return $row;
    }

    # The successful-save/load baseline is not stored in the catalog.
    # A weak row reference and its ID prevent reuse after deletion or reload.
    sub _gcjavRememberSavedCodes
    {
        my ($self) = @_;
        my $fields = $self->{model}->{commonFields};
        my ($idField, $titleField) = @{$fields}{qw(id title)};
        my %saved;
        if ($idField && $titleField)
        {
            foreach my $row (@{$self->{items}->{itemArray} || []})
            {
                next unless ref($row) eq 'HASH' && defined($row->{$idField})
                    && defined($row->{$titleField}) && !ref($row->{$titleField});
                my $entry = {row => $row, id => $row->{$idField}, title => $row->{$titleField}};
                Scalar::Util::weaken($entry->{row});
                $saved{Scalar::Util::refaddr($row)} = $entry;
            }
        }
        $self->{gcjavSavedCodes} = \%saved;
    }

    sub _gcjavCurrentSavedSearchRow
    {
        my ($self) = @_;
        my $items = $self->{items};
        my $panel = $self->{panel};
        return undef unless ref($panel) && ref($items->{panel})
            && Scalar::Util::refaddr($panel) == Scalar::Util::refaddr($items->{panel})
            && !$items->{multipleMode};
        my $idx = $items->{currentItem};
        return undef unless defined($idx) && $idx >= 0;
        my $row = $items->{itemArray}->[$idx];
        my $idField = $self->{model}->{commonFields}->{id};
        my $selected = $self->{itemsView}->getCurrentItems;
        return undef unless $idField && ref($row) eq 'HASH'
            && ref($selected) eq 'ARRAY' && @$selected == 1 && $selected->[0] == $idx
            && defined($row->{$idField});
        my $panelId = eval { $panel->getValue($idField) };
        return undef unless defined($panelId) && $panelId eq $row->{$idField};
        return $row;
    }

    sub _gcjavSavedSearchContext
    {
        my ($self, $query) = @_;
        return undef unless defined($query) && !ref($query) && length($query);
        my $row = $self->_gcjavCurrentSavedSearchRow or return undef;
        my $entry = ($self->{gcjavSavedCodes} || {})->{Scalar::Util::refaddr($row)};
        my $fields = $self->{model}->{commonFields};
        return undef unless $entry && ref($entry->{row}) eq 'HASH'
            && Scalar::Util::refaddr($entry->{row}) == Scalar::Util::refaddr($row)
            && $entry->{id} eq $row->{$fields->{id}};
        my $value = eval { $self->{panel}->getValue($fields->{title}) };
        return undef unless defined($value) && !ref($value) && $value eq $query;
        return {entry => $entry, panel => $self->{panel}, query => $query};
    }

    sub _gcjavValidSavedSearch
    {
        my ($self) = @_;
        my $context = $self->{gcjavSavedSearch} or return undef;
        my $row = $self->_gcjavCurrentSavedSearchRow or return undef;
        my $entry = ($self->{gcjavSavedCodes} || {})->{Scalar::Util::refaddr($row)};
        return undef unless $entry && ref($entry->{row}) eq 'HASH'
            && Scalar::Util::refaddr($entry) == Scalar::Util::refaddr($context->{entry})
            && Scalar::Util::refaddr($entry->{row}) == Scalar::Util::refaddr($row)
            && Scalar::Util::refaddr($self->{panel}) == Scalar::Util::refaddr($context->{panel})
            && $entry->{id} eq $row->{$self->{model}->{commonFields}->{id}};
        # The modal dialog runs timers, so recheck the live input as well.
        my $field = $self->{model}->{commonFields}->{title};
        my $value = eval { $self->{panel}->getValue($field) };
        return undef unless defined($value) && !ref($value) && $value eq $context->{query}
            && defined($row->{$field}) && !ref($row->{$field})
            && ($row->{$field} eq $context->{query} || $row->{$field} eq $entry->{title});
        return $row;
    }

    sub _gcjavRestoreSavedSearchCode
    {
        my ($self, $context) = @_;
        return unless $context && $self->{gcjavSavedSearch}
            && Scalar::Util::refaddr($context) == Scalar::Util::refaddr($self->{gcjavSavedSearch});
        my $row = $self->_gcjavValidSavedSearch or return;
        my $original = $context->{entry}->{title};
        return if $original eq $context->{query};
        my $field = $self->{model}->{commonFields}->{title};
        my $panel = $self->{panel};
        # Use the same field setter and list synchronization as normal editing.
        # Never reload the entire form or reset other pending edits.
        $panel->$field($original);
        $panel->{$field}->setChanged;
        $self->{items}->updateSelectedItemInfoFromPanel(1);
    }

    # Explicit selection of a local completion; typing alone never calls
    # this method. Revalidate both identities before changing the view.
    sub _gcjavOpenDuplicateHint
    {
        my ($self, $panel, $source, $query, $match) = @_;
        return 0 unless ref($panel) && ref($source) eq 'HASH'
            && ref($match) eq 'HASH' && ref($match->{row}) eq 'HASH'
            && defined($match->{title}) && !ref($match->{title})
            && defined($match->{id}) && !ref($match->{id})
            && defined($query) && !ref($query);
        my $current = $self->_gcjavCurrentSavedSearchRow or return 0;
        return 0 unless Scalar::Util::refaddr($panel) == Scalar::Util::refaddr($self->{panel})
            && Scalar::Util::refaddr($source) == Scalar::Util::refaddr($current)
            && Scalar::Util::refaddr($match->{row}) != Scalar::Util::refaddr($current);
        my ($idField, $titleField) = @{$self->{model}->{commonFields}}{qw(id title)};
        my $value = eval { $panel->getValue($titleField) };
        return 0 unless defined($value) && !ref($value) && $value eq $query;
        my $prefix = _gcjavNormalizedMovieCode($query);
        return 0 if length($prefix) < 3;
        my $target = $match->{row};
        my $targetIndex = sub {
            my $rows = $self->{items}->{itemArray} || [];
            for my $idx (0..$#$rows)
            {
                my $row = $rows->[$idx];
                next unless ref($row) eq 'HASH'
                    && Scalar::Util::refaddr($row) == Scalar::Util::refaddr($target);
                return undef unless defined($row->{$idField}) && defined($match->{id})
                    && $row->{$idField} eq $match->{id} && defined($row->{$titleField})
                    && !ref($row->{$titleField}) && $row->{$titleField} eq $match->{title}
                    && index(_gcjavNormalizedMovieCode($row->{$titleField}), $prefix) == 0;
                return $idx;
            }
            return undef;
        };
        return 0 unless defined($targetIndex->());

        # Reuse the previous, tested protection for a blank provisional row
        # and the saved-title recovery for a saved form. If the draft has
        # other edits, retain it instead of silently deleting it.
        my $pending = $self->_gcjavPendingDuplicateRow;
        if ($pending && Scalar::Util::refaddr($pending) == Scalar::Util::refaddr($source))
        {
            $self->_gcjavDiscardDuplicatePlaceholder($prefix, $pending);
        }
        else
        {
            local $self->{gcjavSavedSearch} = $self->_gcjavSavedSearchContext($query);
            if ($self->{gcjavSavedSearch})
            {
                return 0 unless $self->_gcjavValidSavedSearch;
                $self->_gcjavRestoreSavedSearchCode($self->{gcjavSavedSearch});
            }
        }
        # The completion searches the entire collection, even under a
        # filter. Explicitly viewing a hidden match shows all items first.
        if ($self->{filterSearch} && !$self->{filterSearch}->test($target))
        {
            $self->viewAllItems;
        }
        my $idx = $targetIndex->();
        return 0 unless defined($idx);
        $self->{items}->select($idx, 0);
        return 1;
    }

    sub _gcjavDuplicateSnapshot
    {
        my ($data, $titleField) = @_;
        return undef unless ref($data) eq 'HASH' && defined($titleField);
        # The code/title may have been entered for the search. Any other
        # differing field is user data, so leave that row intact.
        my %copy = %$data;
        delete $copy{$titleField};
        local $Storable::canonical = 1;
        return eval { Storable::nfreeze(\%copy) };
    }

    sub _gcjavDuplicateTitleMatches
    {
        my ($value, $initial, $code) = @_;
        return 0 if ref($value) || ref($initial);
        return 1 if !defined($value) && !defined($initial);
        return 1 if defined($value) && defined($initial) && $value eq $initial;
        return defined($value) && defined($code) && length($code)
            && _gcjavNormalizedMovieCode($value) eq $code;
    }

    sub _gcjavDiscardDuplicatePlaceholder
    {
        my ($self, $code, $promptRow) = @_;
        my $current = $self->_gcjavPendingDuplicateRow;
        return unless $current && $promptRow
            && Scalar::Util::refaddr($current) == Scalar::Util::refaddr($promptRow);
        my $idx = $self->{items}->{currentItem};
        my $rows = $self->{items}->{itemArray};
        my $selected = $self->{itemsView}->getCurrentItems;
        my $titleField = $self->{model}->{commonFields}->{title};
        my $rowSnapshot = _gcjavDuplicateSnapshot($current, $titleField);
        my $panelData = eval { $self->{panel}->getAsHash };
        my $panelSnapshot = _gcjavDuplicateSnapshot($panelData, $titleField);
        my $safe = $idx == (scalar(@$rows) - 1)
            && ref($selected) eq 'ARRAY' && @$selected == 1
            && $selected->[0] == $idx
            && defined($rowSnapshot) && defined($self->{gcjavPendingRowSnapshot})
            && $rowSnapshot eq $self->{gcjavPendingRowSnapshot}
            && defined($panelSnapshot) && defined($self->{gcjavPendingPanelSnapshot})
            && $panelSnapshot eq $self->{gcjavPendingPanelSnapshot}
            && _gcjavDuplicateTitleMatches($current->{$titleField},
                $self->{gcjavPendingRowTitle}, $code)
            && _gcjavDuplicateTitleMatches($panelData->{$titleField},
                $self->{gcjavPendingPanelTitle}, $code);
        my $revision = $self->{gcjavDirtyRevision} || 0;
        my $restoreClean = !$self->{gcjavPendingWasDirty}
            && defined($self->{gcjavPendingDirtyRevision})
            && $self->{gcjavPendingDirtyRevision} == $revision;

        # A refused cleanup must never arm a later deletion.
        $self->_gcjavClearPendingDuplicate;
        return unless $safe;
        $self->{items}->removeCurrentItems;
        $self->setNbItems;
        # If anything else changed after the placeholder was created,
        # conservatively keep the unsaved-changes flag.
        $self->removeUpdatedMark if $restoreClean
            && ($self->{gcjavDirtyRevision} || 0) == $revision;
    }

    sub _gcjavConfirmDuplicate
    {
        my ($self, $info, $excludeCurrent, $preflight) = @_;
        return 1 if !$info || ref($info) ne 'HASH';
        my $field = $self->{model}->{commonFields}->{title};
        return 1 if !$field;
        my $code = _gcjavNormalizedMovieCode($info->{$field});
        return 1 if !$code;
        if (!$preflight && defined($self->{gcjavDuplicateApprovedCode}))
        {
            my $approved = delete $self->{gcjavDuplicateApprovedCode};
            my $savedApproval = delete $self->{gcjavSavedDuplicateApproval};
            my $saved = $self->_gcjavValidSavedSearch;
            return 1 if $excludeCurrent && $approved eq $code
                && ($self->_gcjavPendingDuplicateRow
                    || ($saved && $savedApproval
                        && Scalar::Util::refaddr($savedApproval) ==
                           Scalar::Util::refaddr($self->{gcjavSavedSearch})));
        }
        my $currentIndex = $self->{items}->{currentItem};
        for (my $existingIndex = 0;
             $existingIndex < @{$self->{items}->{itemArray} || []};
             $existingIndex++)
        {
            # The current form may be a newly created placeholder or an
            # existing movie being refreshed; neither is its own duplicate.
            next if $excludeCurrent && defined($currentIndex)
                 && $existingIndex == $currentIndex;
            my $existing = $self->{items}->{itemArray}->[$existingIndex];
            next if ref($existing) ne 'HASH';
            next if _gcjavNormalizedMovieCode($existing->{$field}) ne $code;
            my $promptRow = $excludeCurrent ? $self->_gcjavPendingDuplicateRow : undef;
            my $savedPrompt = $excludeCurrent && !$promptRow && $self->_gcjavValidSavedSearch
                ? $self->{gcjavSavedSearch} : undef;
            my $dialog = Gtk3::Dialog->new(
                'Pelicula ya existente', $self,
                [qw/modal destroy-with-parent/],
                'Ver existente' => 1,
                'Agregar de todas formas' => 2,
                'Cancelar' => 0
            );
            # GTK/Cygwin: use a client-side header colored by the active skin.
            if ($^O =~ /(?:win32|cygwin)/i)
            {
                eval {
                    my $header = Gtk3::HeaderBar->new;
                    $header->set_show_close_button(1);
                    $header->set_has_subtitle(0);
                    $header->set_name('GCJavTitleBar');
                    $header->set_title('Pelicula ya existente');
                    $dialog->set_titlebar($header);
                    1;
                } or warn "RC3 duplicate dialog header unavailable: $@";
            }
            my $label = Gtk3::Label->new(
                "La pelicula ".$info->{$field}." ya existe en tu coleccion.\n\n¿Que queres hacer?"
            );
            $dialog->get_content_area->pack_start($label, 1, 1, 14);
            $dialog->set_default_response(1);
            $dialog->show_all;
            my $answer = $dialog->run;
            $dialog->destroy;
            my $currentPending = $self->_gcjavPendingDuplicateRow;
            if ($answer == 2 && $preflight && $promptRow && $currentPending
                && Scalar::Util::refaddr($promptRow) == Scalar::Util::refaddr($currentPending))
            {
                # Approval applies only to this pending row and code.
                $self->{gcjavDuplicateApprovedCode} = $code;
            }
            if ($answer == 2 && $preflight && $savedPrompt && $self->_gcjavValidSavedSearch
                && Scalar::Util::refaddr($savedPrompt) == Scalar::Util::refaddr($self->{gcjavSavedSearch}))
            {
                $self->{gcjavDuplicateApprovedCode} = $code;
                $self->{gcjavSavedDuplicateApproval} = $savedPrompt;
                Scalar::Util::weaken($self->{gcjavSavedDuplicateApproval});
            }
            if ($answer != 2 && $excludeCurrent)
            {
                if ($promptRow)
                {
                    $self->_gcjavDiscardDuplicatePlaceholder($code, $promptRow);
                }
                elsif ($savedPrompt)
                {
                    $self->_gcjavRestoreSavedSearchCode($savedPrompt);
                }
            }
            if ($answer == 1)
            {
                # Select the existing item, without changing its information.
                my $idField = $self->{model}->{commonFields}->{id};
                my $existingId = $existing->{$idField};
                if (defined($existingId))
                {
                    for (my $i = 0; $i < @{$self->{items}->{itemArray}}; $i++)
                    {
                        if (defined($self->{items}->{itemArray}->[$i]->{$idField})
                            && $self->{items}->{itemArray}->[$i]->{$idField} eq $existingId)
                        {
                            $self->{items}->select($i, 0);
                            last;
                        }
                    }
                }
            }
            return $answer == 2 ? 1 : 0;
        }
        return 1;
    }

    sub addItem
    {
        my ($self, $info, $newItem, $keepId, $defaultValues) = @_;

        my $ignore = $self->{ignoreString};

        if ($newItem)
        {
            # Do not warn for an empty manual form; only for populated movie codes.
            return if !$defaultValues && !$self->_gcjavConfirmDuplicate($info);
            $self->markAsUpdated;
            my $id = $self->{items}->addItem($info, $keepId);
            my @picFields = ();
            for my $field (@{$self->{model}->{fieldsNames}})
            {
                if (($self->{model}->{fieldsInfo}->{$field}->{type} eq 'image') || ($self->{model}->{fieldsInfo}->{$field}->{type} eq 'images'))
                {
                    push @picFields, $field;
                    next;
                }
                $self->{panel}->$field($info->{$field});
            }
            $self->{panel}->selectTitle;
            my $title = $info->{$self->{model}->{commonFields}->{title}};
            my $imagePrefix = $self->{imagePrefix};
            foreach my $pic(@picFields)
            {
                if ($info->{$pic} && ($info->{$pic} ne $ignore))
                {
                    $self->checkPictureToBeRemoved($self->{panel}->$pic);
                    $info->{$pic} = $self->downloadPicture($info->{$pic}, $title)
                        if !$defaultValues;

                    # Only set the picture if one was returned. Otherwise the download was rejected, so stick with
                    # the existing picture
                    if ($info->{$pic})
                    {
                        $self->{panel}->$pic($info->{$pic})
                    }
                    else
                    {
                        $info->{$pic} = $ignore;
                    }
                }
            }
            $self->{items}->updateSelectedItemInfoFromPanel(1);
            $self->{panel}->show if $self->{itemsView}->getNbItems;
            $self->setNbItems;
            my $idField = $self->{model}->{commonFields}->{id};
            $self->{panel}->$idField($id);
            $self->markAsUpdated;
        }
        else
        {
            my $previous = $self->{panel}->getAsHash;
            my @picFields = ();
            foreach my $field(@{$self->{model}->{fieldsNames}})
            {
                if (($self->{model}->{fieldsInfo}->{$field}->{type} eq 'image') || ($self->{model}->{fieldsInfo}->{$field}->{type} eq 'images'))
                {
                    push @picFields, $field;
                    next;
                }
                if (  ($self->{model}->{fieldsInfo}->{$field}->{imported}
                    && $self->{model}->{fieldsInfo}->{$field}->{imported} ne 'true')
                 || (! $info->{$field})
                 || ($info->{$field} eq $ignore)
                 || ($info->{$field} eq ''))
                {
                    $info->{$field} = $previous->{$field};
                }
                else
                {
                    #GTK3 : SimpleList not protected against additional columns
                    $self->{panel}->$field($info->{$field});
                }
            }
            my $title = $info->{$self->{model}->{commonFields}->{title}};
            my $imagePrefix = $self->{imagePrefix};
            foreach my $pic(@picFields)
            {
                if ($info->{$pic} && ($info->{$pic} ne $ignore))
                {
                    $self->checkPictureToBeRemoved($self->{panel}->$pic);
                    $info->{$pic} = $self->downloadPicture($info->{$pic}, $title);

                    # Only set the picture if one was returned. Otherwise the download was rejected, so stick with
                    # the existing picture
                    if ($info->{$pic})
                    {
                        $self->{panel}->$pic($info->{$pic})
                    }
                    else
                    {
                        $info->{$pic} = $ignore;
                    }
                }
                $info->{$pic} = $previous->{$pic} if ($info->{$pic} && $info->{$pic} eq $ignore);
            }

            $self->{items}->updateSelectedItemInfoFromPanel(1);
            $self->{itemsView}->showCurrent;
            $self->_gcjavClearPendingDuplicate;
        }
        $self->{panel}->dataChanged($info);
    }

    sub downloadPicture
    {
        my ($self, $pictureUrl, $title) = @_;

        $title ||= $self->{panel}->getValue($self->{model}->{commonFields}->{title});
        my $pictures;
        if (ref($pictureUrl) eq 'ARRAY')
        {
            $pictures = $pictureUrl;
        }
        else
        {
            $pictures = [$pictureUrl];
        }
        my @result;
        for my $picInfo(@$pictures)
        {
            my $picUrl = $picInfo;
            my $cleanPicUrl = $picUrl;
            $cleanPicUrl =~ s/\?.*//;
            my ($name,$path,$suffix) = fileparse($cleanPicUrl, "\.gif", "\.jpg", "\.jpeg", "\.png", "\.webp");
            $suffix ||= $self->{defaultPictureSuffix};
            my $picture = $self->getUniqueImageFileName($suffix, $title);

            if ($picUrl =~ m|^http://127\.0\.0\.1:53118/cover\?token=([^&]+)|)
            {
                # GCJav: bypass GCUtils::downloadFile completely for Bridge covers.
                # The Bridge is local, so use a tiny raw HTTP client and write the
                # bytes directly to GCJav's final image filename.
                my $token = $1;
                my $sock = IO::Socket::INET->new(
                    PeerAddr => '127.0.0.1',
                    PeerPort => 53118,
                    Proto    => 'tcp',
                    Timeout  => 5
                );
                my $ok = 0;
                if ($sock)
                {
                    binmode($sock);
                    print $sock "GET /cover?token=$token HTTP/1.0\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n";
                    local $/;
                    my $resp = <$sock>;
                    close $sock;
                    if (defined $resp && $resp =~ /\AHTTP\/1\.[01]\s+200\b.*?\r?\n\r?\n(.*)\z/s)
                    {
                        my $bytes = $1;
                        if (length($bytes) > 1000 && open(my $fh, '>:raw', localName($picture)))
                        {
                            print $fh $bytes;
                            close $fh;
                            $ok = 1;
                            warn "GCJav: portada Bridge copiada directamente ($token, ".length($bytes)." bytes)\n";
                        }
                    }
                }
                if (!$ok)
                {
                    unlink localName($picture) if -e localName($picture);
                    $picture = "";
                    warn "GCJav: portada Bridge no disponible; se continúa sin imagen\n";
                }
            }
            elsif ($picUrl =~ m|^https?://|)
            {
                # Never let a remote cover block GCJav. Metadata is more important
                # than the image; remote cover retrieval is delegated to Brave.
                warn "GCJav: URL remota de portada ignorada: $picUrl\n";
                $picture = "";
            }
            else
            {
                copy localName($picUrl), localName($picture);
            }
            $self->{items}->markToBeAdded($picture)
                if ($picture);
            push @result, [$self->transformPicturePath($picture)];
        }
        if (ref($pictureUrl) eq 'ARRAY')
        {
            return \@result;
        }
        else
        {
            return $result[0]->[0];
        }
    }

    sub transformPicturePath
    {
        my ($self, $path, $file) = @_;

        return '' if !$path;
        $file ||= $self->{options}->file;
        $path = GCUtils::getDisplayedImage($path, $path, $file);
        my $dir = undef;
        $dir = dirname($file) if $file;
        return GCUtils::pathToUnix(File::Spec->rel2abs($path,$dir), 1)
            if !$self->{options}->useRelativePaths;
        return GCUtils::pathToUnix(File::Spec->abs2rel($path,$dir))
            if File::Spec->file_name_is_absolute($path);
        return GCUtils::pathToUnix($path);
    }

    sub addBookmark
    {
        my $self = shift;

        my $dialog = $self->getDialog('BookmarkAdder');
        $dialog->setBookmark($self->{options}->file, $self->{items}->getInformation->{name});
        $dialog->setBookmarksFolders($self->{bookmarksLoader}->{bookmarks});
        if ($dialog->show)
        {
            $self->{bookmarksLoader}->save($dialog->getBookmarks);
        }
    }

    sub editBookmark
    {
        my $self = shift;

        my $dialog = new GCBookmarksEditDialog($self);

        $dialog->setBookmarksFolders($self->{bookmarksLoader}->{bookmarks});
        if ($dialog->show)
        {
            $self->{bookmarksLoader}->save($dialog->getBookmarks);
        }
    }

    sub addFileHistory
    {
        my ($self, $filename) = @_;

        $filename =~ s|/|\\|g if $^O =~ /win32/i;
        $self->{options}->historysize(5) if !$self->{options}->exists('historysize');
        my $maxSize = $self->{options}->historysize;
        my @historyArray = split(/\|/, $self->{options}->history);
        my $idx = 0;
        # Remove previous occurence in history if any
        foreach my $file(@historyArray)
        {
            if ($filename eq $file)
            {
                splice @historyArray, $idx, 1;
                last;
            }
            $idx++;
        }
        # Prepend filename
        splice @historyArray, 0, 0, $filename;
        # Shrink array if too big
        if (scalar @historyArray > $maxSize)
        {
            $#historyArray = $maxSize - 1;
        }
        $self->{options}->history(join '|', @historyArray);
        $self->{menubar}->{menuHistory} = new Gtk3::Menu;
        $self->{menubar}->addHistoryMenu(\@historyArray);
    }

    sub openFile
    {
        my ($self, $filename, $skipSaveCheck) = @_;

        # A restore has already saved pending edits before replacing the .gcs.
        # Do not let the old in-memory collection overwrite that restored file.
        return if !$skipSaveCheck && !$self->checkAndSave;
        return if (! $filename);
        if (! -r localName($filename))
        {
            my $dialog = Gtk3::MessageDialog->new($self,
                                          [qw/modal destroy-with-parent/],
                                          'error',
                                          'cancel',
                                          $self->{lang}->{UpdateFileNotFound});
            $dialog->set_position('center-on-parent');
            $dialog->run();
            $dialog->destroy;
            return;
        }
        # A collection change invalidates all pending and saved row identities.
        $self->_gcjavClearPendingDuplicate;
        delete $self->{gcjavSavedCodes};
        my ($success, $error) = (1, undef);
        $self->initProgress($self->{lang}->{StatusLoad});
        $self->{openingFile} = 1;
        my $previousFile = $self->{options}->file;
        $self->savePreferences;
        my $previousModel;
        $previousModel = $self->{model}->getName
            if $self->{model};
        my @collectionVersion = split(/\./, $self->{items}->getVersion($filename));
        if (@collectionVersion)
        {
            my @softVersion = split (/\./, $self->{version});

            # We only use 2 major numbers. Last one should not impact data
            if (($collectionVersion[0] > $softVersion[0])
             || (($collectionVersion[0] == $softVersion[0])
              && ($collectionVersion[1] > $softVersion[1])))
            {
                 my $dialog = Gtk3::MessageDialog->new($self,
                                                      [qw/modal destroy-with-parent/],
                                                      'warning',
                                                      'yes-no',
                                                      $self->{lang}->{OpenVersionWarning}
                                                     ."\n\n"
                                                     .$self->{lang}->{OpenVersionQuestion});
                $dialog->set_default_response('cancel');
                $dialog->set_position('center-on-parent');
                my $response = $dialog->run;
                $success = 0 if $response eq 'no';
                $dialog->destroy;
            }
        }

        if ($success)
        {
            ($success, $error) = $self->{items}->load($filename, $self, 1);
            if ($success)
            {
                $self->checkDefaultImage;
                $self->{filterSearch}->clear if $previousModel ne $self->{model}->getName;
                $self->refreshFilters;
                $self->viewAllItems;
                $self->addFileHistory($filename);
                $self->setFile($filename);
                $self->{options}->save;
                $self->selectFirst;
                $self->_gcjavRememberSavedCodes;
                $self->refreshTitle;
                $self->{menubar}->setLock($self->{items}->getLock);
                $self->endProgress;
            }
            else
            {
                my $dialog = new GCCriticalErrorDialog(
                    $self,
                    GCUtils::formatOpenSaveError(
                        $self->{lang},
                        $filename,
                        $error
                    )
                );
                $dialog->show;
            }
        }

        if (!$success)
        {
            if ($previousFile && $previousFile ne $filename)
            {
                $success = $self->openFile($previousFile);
            }
            else
            {
                $self->setFile("");
                $self->endProgress;
            }
        }
        $self->{openingFile} = 0;
        # Just to be sure
        $self->{saveIsNeeded} = 0;
        return $success;
    }

    sub openList
    {
        my $self = shift;

        my $fileDialog = new GCFileChooserDialog($self->{lang}->{OpenList}, $self, 'open', 1);
        $fileDialog->set_pattern_filter([$self->{lang}->{FileGCstarFiles}, '*.gcs']);

        $fileDialog->set_filename($self->{options}->file);
        my $response = $fileDialog->run;
        if ($response eq 'ok')
        {
            my $fileName = $fileDialog->get_filename;
            $fileDialog->destroy;
            $self->openFile($fileName);
        }
        else
        {
            $fileDialog->destroy;
        }
    }

    sub newList
    {
        my ($self, $modelName, $modelAlreadySet, $saveAlreadyDone) = @_;

        return if !$saveAlreadyDone && !$self->checkAndSave;
        $self->_gcjavClearPendingDuplicate;
        delete $self->{gcjavSavedCodes};

        if (!$modelAlreadySet)
        {
            if ($modelName)
            {
                $self->setCurrentModel(
                    $self->{modelsFactory}->getModel($modelName)
                );
            }
            else
            {
                # GCJav is a dedicated JAV application: always use the film/JAV model.
                # Do not show GCstar's legacy collection-model chooser.
                $self->setCurrentModel(
                    $self->{modelsFactory}->getModel('GCfilms')
                );
            }
        }
        $self->{items}->clearList;
        $self->reloadDone(1);
        $self->setFile('');
        $self->{menubar}->setAddBookmarkActive(0);
        $self->refreshTitle;
    }


    # ---------------------------------------------------------------
    # GCJav backup / restore
    # ---------------------------------------------------------------
    sub _gcjavBackupDir
    {
        my $self = shift;
        my $docs = $ENV{USERPROFILE} ? File::Spec->catdir($ENV{USERPROFILE}, 'Documents')
                                     : File::Spec->tmpdir();
        my $dir = File::Spec->catdir($docs, 'JavKT9', 'Backups');
        eval { mkpath(localName($dir)) if !-d localName($dir); };
        return $dir;
    }

    # Dialogos de backup/restauracion con el tema activo de JavKT9.
    # No cambia la logica de respaldo. La ventana principal sigue siendo nativa.
    sub _gcjavBackupPalette
    {
        my $self = shift;
        my $theme = 'Dark Purple';
        eval { require GCJavSkins; $theme = GCJavSkins::current(); 1; };

        my %colors = (
            'KT9V1'  => ['#111015','#1B171E','#EEEAF0','#AFA3AD','#85223F','#FFFFFF','#3E303A'],
            'Obsidiana' => ['#120E18','#1D1523','#F6EAF4','#BEA8BC','#9C2866','#FFFFFF','#463249'],
            'Zafiro'    => ['#06111E','#0A2036','#E5F3FF','#98B6D0','#1764BD','#FFFFFF','#254966'],
            'Esmeralda' => ['#071710','#0B241A','#E5FDF2','#9ACBB7','#018659','#FFFFFF','#21533F'],
            'Carmesí'   => ['#130A0E','#241015','#FFF0F1','#D2AAB0','#BA2944','#FFFFFF','#67303A'],
            'Marfil'    => ['#F7F0E8','#EEE2D6','#37271F','#786B62','#8B552D','#FFFFFF','#D2B8A3'],
            'Dark Purple'    => ['#17121F','#241B31','#EDE8F5','#B7A8C9','#8F5BC8','#FFFFFF','#3A3049'],
            'Midnight Blue'  => ['#101925','#19283A','#EAF1F9','#AFC1D5','#428BD4','#FFFFFF','#30465B'],
            'Silver Light'   => ['#F3F6FB','#FFFFFF','#203246','#66798F','#2B7DE9','#FFFFFF','#C2D1E0'],
            'Pink Pulse'     => ['#120B16','#25122A','#FCECF8','#D4B2C5','#FF2E93','#FFFFFF','#6A2452'],
            'Obsidian Cyan'  => ['#071018','#12212F','#E8F6FF','#8CB1C8','#18BFEA','#05131A','#26384A'],
            'Noir Gold'      => ['#090909','#1C1C1C','#F6F1CF','#BDAF71','#E7C64A','#16120A','#4B421E'],
            'Sakura Crimson' => ['#120708','#241015','#FFF1F4','#D8A4B0','#E63E63','#FFFFFF','#6E2435'],
        );
        return @{$colors{$theme} || $colors{'Dark Purple'}};
    }

    # Devuelve 'ok', 'yes' o 'cancel'; la confirmacion sigue siendo explicita.
    # Presentacion ampliada de backup/restauracion.
    # Importante: HeaderBar solo en el dialogo MODAL, nunca en la ventana principal:
    # la ventana principal conserva su barra nativa y la restauracion en Windows.
    sub _gcjavShowBackupDialog
    {
        my ($self, $type, $title, $message, $confirm) = @_;
        my ($bg, $panel, $fg, $muted, $accent, $onAccent, $edge) =
            $self->_gcjavBackupPalette;

        # El tono principal sigue SIEMPRE al tema elegido. Solo el simbolo
        # del aviso cambia de color segun el tipo de mensaje.
        my $iconColor = $type eq 'warning' ? '#F1B94E' :
                        $type eq 'error'   ? '#ED6978' : $accent;
        my $iconText  = ($type eq 'warning' || $type eq 'error')
                        ? '#181A1D' : $onAccent;
        my $symbol = $type eq 'warning' ? '!' :
                     $type eq 'error'   ? '!' : '✓';

        my $dialog;
        my $provider;
        my $screen;
        my $answer = 'cancel';
        my $ok = eval {
            if ($confirm)
            {
                $dialog = Gtk3::Dialog->new(
                    'JavKT9 - Copias de seguridad', $self,
                    [qw/modal destroy-with-parent/],
                    'Cancelar' => 'cancel', 'Si, restaurar' => 'yes'
                );
                $dialog->set_default_response('cancel');
            }
            else
            {
                $dialog = Gtk3::Dialog->new(
                    'JavKT9 - Copias de seguridad', $self,
                    [qw/modal destroy-with-parent/],
                    'Aceptar' => 'ok'
                );
                $dialog->set_default_response('ok');
            }
            $dialog->set_name('GCJavBackupDialog');
            $dialog->set_position('center-on-parent');
            $dialog->set_default_size(770, $confirm ? 420 : 395);
            $dialog->set_resizable(1);

            # GTK dibuja una barra superior del MISMO tema para este aviso;
            # no modifica Gtk3::HeaderBar de la ventana principal.
            eval {
                my $titlebar = Gtk3::HeaderBar->new;
                $titlebar->set_show_close_button(1);
                $titlebar->set_has_subtitle(0);
                $titlebar->set_size_request(-1, 46);
                $titlebar->set_name('GCJavBackupTitlebar');
                $titlebar->set_title('JavKT9 · Copias de seguridad');
                $dialog->set_titlebar($titlebar);
                1;
            } or warn "JavKT9: barra de tema de aviso no disponible: $@";

            my $content = $dialog->get_content_area;
            $content->set_spacing(0);
            my $outer = Gtk3::Box->new('vertical', 22);
            $outer->set_name('GCJavBackupOuter');
            $outer->set_border_width(32);
            $content->pack_start($outer, 1, 1, 0);

            my $header = Gtk3::Box->new('horizontal', 18);
            $header->set_name('GCJavBackupHeader');
            $outer->pack_start($header, 0, 0, 0);

            my $icon = Gtk3::Label->new($symbol);
            $icon->set_name('GCJavBackupIcon');
            $icon->set_xalign(0.5);
            $icon->set_yalign(0.5);
            $icon->set_size_request(58, 58);
            $header->pack_start($icon, 0, 0, 0);

            my $headings = Gtk3::Box->new('vertical', 7);
            $header->pack_start($headings, 1, 1, 0);
            my $heading = Gtk3::Label->new($title);
            $heading->set_name('GCJavBackupHeading');
            $heading->set_xalign(0);
            $heading->set_line_wrap(1);
            $headings->pack_start($heading, 0, 0, 0);

            my $sub = $type eq 'error' ? 'Tus archivos originales estan protegidos.' :
                      $type eq 'warning' ? 'Revisa los detalles antes de confirmar.' :
                      'Colecciones, portadas y favoritos';
            my $subtitle = Gtk3::Label->new($sub);
            $subtitle->set_name('GCJavBackupSubtitle');
            $subtitle->set_xalign(0);
            $subtitle->set_line_wrap(1);
            $headings->pack_start($subtitle, 0, 0, 0);

            my $details = Gtk3::Box->new('vertical', 16);
            $details->set_name('GCJavBackupDetails');
            $outer->pack_start($details, 1, 1, 0);

            # Parrafos separados: textos grandes, selectables y rutas largas
            # ajustadas a la ventana, en lugar de un bloque pequeno de texto.
            my @paragraphs = split(/\n\s*\n/, $message);
            foreach my $i (0..$#paragraphs)
            {
                my $paragraph = Gtk3::Label->new($paragraphs[$i]);
                $paragraph->set_name($confirm && $i == $#paragraphs
                                     ? 'GCJavBackupQuestion' : 'GCJavBackupBody');
                $paragraph->set_xalign(0);
                $paragraph->set_yalign(0);
                $paragraph->set_line_wrap(1);
                $paragraph->set_line_wrap_mode('char');
                $paragraph->set_selectable(1);
                $paragraph->set_max_width_chars(73);
                $details->pack_start($paragraph, 0, 0, 0);
            }

            my $css = qq{
                #GCJavBackupDialog,
                #GCJavBackupDialog box {
                    background-color: $bg; color: $fg;
                }
                #GCJavBackupTitlebar, #GCJavBackupTitlebar box {
                    background-image: none; background-color: $panel;
                    color: $fg; border-color: $edge;
                    box-shadow: none; border-bottom: 2px solid $accent;
                    min-height: 44px;
                }
                #GCJavBackupTitlebar label,
                #GCJavBackupTitlebar .title {
                    color: $fg; font-size: 15px; font-weight: bold;
                }
                #GCJavBackupTitlebar button {
                    background-image: none; background-color: transparent;
                    color: $fg; border: 0; box-shadow: none;
                }
                #GCJavBackupTitlebar button:hover {
                    background-color: $edge; color: $fg;
                }
                #GCJavBackupDialog #GCJavBackupHeading {
                    color: $fg; font-size: 24px; font-weight: bold;
                }
                #GCJavBackupDialog #GCJavBackupSubtitle {
                    color: $muted; font-size: 15px;
                }
                #GCJavBackupDialog #GCJavBackupIcon {
                    background-color: $iconColor; color: $iconText;
                    font-size: 27px; font-weight: bold;
                    border-radius: 29px; padding: 8px;
                }
                #GCJavBackupDialog #GCJavBackupDetails {
                    background-color: $panel;
                    border: 1px solid $edge;
                    border-radius: 12px; padding: 24px;
                }
                #GCJavBackupDialog #GCJavBackupBody,
                #GCJavBackupDialog #GCJavBackupQuestion {
                    background-color: $panel; color: $fg;
                    font-size: 16px;
                }
                #GCJavBackupDialog #GCJavBackupQuestion {
                    color: $accent; font-weight: bold; font-size: 17px;
                }
                #GCJavBackupDialog button {
                    background-image: none; background-color: $accent;
                    color: $onAccent; font-size: 16px; font-weight: bold;
                    min-height: 38px; min-width: 138px;
                    border-radius: 9px; padding: 10px 24px;
                    border: 1px solid $accent;
                }
                #GCJavBackupDialog #GCJavBackupCancelButton {
                    background-image: none; background-color: $panel;
                    color: $fg; border: 1px solid $edge;
                }
                #GCJavBackupDialog #GCJavBackupCancelButton:hover {
                    background-color: $edge; color: $fg;
                }
                #GCJavBackupDialog button:hover {
                    background-color: $edge; color: $fg;
                }
                #GCJavBackupDialog button:focus {
                    outline-color: $accent;
                }
            };
            $provider = Gtk3::CssProvider->new;
            $provider->load_from_data($css);
            $screen = $dialog->get_screen;
            Gtk3::StyleContext::add_provider_for_screen($screen, $provider, 950);

            eval {
                if ($confirm)
                {
                    my $cancel = $dialog->get_widget_for_response('cancel');
                    $cancel->set_name('GCJavBackupCancelButton') if $cancel;
                }
                1;
            };
            $dialog->show_all;
            $answer = $dialog->run;
            1;
        };
        my $error = $@;
        eval { $dialog->destroy if $dialog; };
        eval {
            Gtk3::StyleContext::remove_provider_for_screen($screen, $provider)
                if $provider && $screen;
        };

        if (!$ok)
        {
            warn "JavKT9: el aviso visual no estuvo disponible: $error";
            # Si falla el dibujo del dialogo, se conserva la respuesta segura.
            my $buttons = $confirm ? 'yes-no' : 'ok';
            my $fallback = Gtk3::MessageDialog->new(
                $self, [qw/modal destroy-with-parent/],
                $type || 'info', $buttons, $message
            );
            $fallback->set_position('center-on-parent');
            $answer = $fallback->run;
            $fallback->destroy;
        }
        return $answer;
    }

    sub _gcjavInfo
    {
        my ($self, $type, $msg) = @_;
        $type ||= 'info';
        my $title = 'JavKT9';
        my $text = $msg;
        if ($msg =~ /^Backup creado correctamente:\n([^\n]+)\n\n(.*)$/s)
        {
            $title = 'Copia de seguridad completada';
            $text = "Archivo de respaldo:\n$1\n\n$2";
        }
        elsif ($msg =~ /^Backup restaurado y colecci[oó]n recargada correctamente\./i)
        {
            $title = 'Coleccion restaurada correctamente';
            $text = 'La coleccion fue recuperada y se abrio nuevamente. '
                  .'Las caratulas disponibles se mantienen.';
        }
        elsif ($type eq 'error')
        {
            $title = 'No se pudo completar la operacion';
        }
        elsif ($type eq 'warning')
        {
            $title = 'Atencion';
        }
        $self->_gcjavShowBackupDialog($type, $title, $text, 0);
    }

    sub gcjavOpenBackupFolder
    {
        my $self = shift;
        my $dir = $self->_gcjavBackupDir;
        system(1, 'explorer.exe', localName($dir)) if $^O =~ /win32/i;
    }

    # Validate each ZIP member using the supported extraction API.
    # Extract into a fixed scratch path, never a path supplied by the ZIP.
    sub _gcjavVerifyZipMembers
    {
        my ($self, $zip) = @_;
        my $dir = tempdir('javkt9-zipcheck-XXXXXX', TMPDIR => 1, CLEANUP => 0);
        my $scratch = File::Spec->catfile($dir, 'member-check');
        my $ok = eval {
            for my $member ($zip->members)
            {
                next if $member->isDirectory;
                die "No se pudo validar: ".$member->fileName
                    if $member->extractToFileNamed($scratch) != AZ_OK;
                unlink($scratch) or die "No se pudo borrar el temporal de validacion";
            }
            1;
        };
        my $error = $@;
        rmtree($dir);
        return ($ok ? 1 : 0, $error);
    }

    # RC3: construir un catalogo PORTATIL solo para el backup.
    # No modifica el .gcs abierto ni cambia las caratulas compartidas.
    # Resuelve rutas reales referenciadas por image= (incluso sin extension).
    sub _gcjavPortableGcsForBackup
    {
        my ($self, $collection, $imagesDir) = @_;
        my $imgBase = $imagesDir ? basename($imagesDir) : '';
        die "No se encontro el directorio de imagenes configurado" if !$imgBase;
        die "Nombre de carpeta de imagenes invalido" if
            $imgBase =~ m{[/\\]} || $imgBase eq '.' || $imgBase eq '..';
        open(my $in, '<:raw', localName($collection))
            or die "No se pudo leer la coleccion original: $!";
        local $/;
        my $xml = <$in>;
        close($in);
        die "La coleccion esta vacia" if !defined($xml) || !length($xml);

        my (%seen, @covers);
        # Recorrer SOLO los atributos image= de los elementos <item>.
        # Otros campos XML no se editan; se preserva el contenido original.
        $xml =~ s{(<item\b[^>]*?\bimage=")([^"]+)(")}{
            my ($prefix, $ref, $suffix) = ($1, $2, $3);
            my $source = GCUtils::getDisplayedImage($ref, '', $collection);
            die "No se encuentra la caratula referenciada: $ref"
                if !$source || !-f localName($source);
            $source = localName($source);
            my $member;
            if (exists $seen{$source})
            {
                $member = $seen{$source};
            }
            else
            {
                my $index = scalar(@covers) + 1;
                my $name = basename($source);
                $name =~ s/[^A-Za-z0-9_.-]/_/g;
                $name = 'imagen' if $name eq '';
                $member = $imgBase.'/respaldo-'.sprintf('%05d', $index).'_'.$name;
                $seen{$source} = $member;
                push @covers, [$source, $member];
            }
            $prefix.$member.$suffix;
        }gex;

        return ($xml, \@covers);
    }

    sub gcjavCreateBackup
    {
        my $self = shift;
        if (!$self->{options}->file)
        {
            $self->_gcjavInfo('warning', "Primero guarda la colección (.gcs).");
            return;
        }

        return if !$self->saveList;

        my $collection = $self->{options}->file;
        my $imagesDir  = $self->getImagesDir;
        my $backupDir  = $self->_gcjavBackupDir;
        my $stamp      = strftime('%Y-%m-%d_%H-%M-%S', localtime);
        my $base       = basename($collection, '.gcs');
        my $zipFile    = File::Spec->catfile($backupDir, "GCJav_${base}_${stamp}.zip");

        # Copia portable del catalogo DENTRO del ZIP; no se toca el .gcs real.
        my ($portableXml, $referencedCovers);
        my $portableOk = eval {
            ($portableXml, $referencedCovers) =
                $self->_gcjavPortableGcsForBackup($collection, $imagesDir);
            1;
        };
        if (!$portableOk)
        {
            my $reason = $@ || 'Error desconocido al reunir caratulas';
            $self->_gcjavInfo('error',
                "No se creo el respaldo porque faltan imagenes.\n$reason\n".
                "La coleccion original no fue modificada.");
            return;
        }

        my $zip = Archive::Zip->new();
        if (!$zip->addString($portableXml, basename($collection)))
        {
            $self->_gcjavInfo('error', "No se pudo agregar la coleccion al ZIP.");
            return;
        }
        # Incluir todas las imagenes efectivamente referenciadas por item.image.
        # Respetar nombres sin extension y compartir cada archivo una sola vez.
        for my $cover (@{$referencedCovers})
        {
            my ($source, $memberName) = @{$cover};
            if (!$zip->addFile($source, $memberName))
            {
                $self->_gcjavInfo('error',
                    "No se pudo incorporar la caratula al ZIP: $memberName");
                return;
            }
        }

        # Favorites are stored outside the .gcs catalog. Include their
        # portable JSON data when available, without modifying user settings.
        my $favRoot = $ENV{LOCALAPPDATA} || $ENV{APPDATA};
        if ($favRoot)
        {
            my $favFile = File::Spec->catfile(
                $favRoot, ($ENV{JAVKT9_PROFILE_DIR} || 'JavKT9'),
                'person-favorites.json');
            if (-f localName($favFile))
            {
                my $member = $zip->addFile(localName($favFile),
                                           'JavKT9/person-favorites.json');
                if (!$member)
                {
                    $self->_gcjavInfo('error',
                        "No se pudieron incluir los favoritos en el respaldo.");
                    return;
                }
            }
        }

        if ($imagesDir && -d localName($imagesDir))
        {
            my $imgBase = basename($imagesDir);
            $zip->addTree(localName($imagesDir), $imgBase);
        }

        my $readme = "GCJav Backup\nColeccion: ".basename($collection).
                     "\nFecha: $stamp\nImagenes: ".basename($imagesDir || '')."\n";
        $zip->addString($readme, 'GCJav-Backup.txt');

        if ($zip->writeToFileNamed(localName($zipFile)) != AZ_OK)
        {
            unlink(localName($zipFile));
            $self->_gcjavInfo('error', "No se pudo crear el backup:\n$zipFile");
            return;
        }

        # RC2: reopen and verify the written archive before considering it
        # a successful backup or pruning any older, known-good backups.
        my $verify = Archive::Zip->new();
        my ($verified, $verifyError) = (0, '');
        if ($verify->read(localName($zipFile)) == AZ_OK)
        {
            ($verified, $verifyError) = $self->_gcjavVerifyZipMembers($verify);
        }
        # No confirmar exito si falta una sola caratula referenciada.
        my %zipNames = map { $_->fileName => 1 } $verify->members;
        my $coversVerified = 1;
        for my $cover (@{$referencedCovers})
        {
            if (!$zipNames{$cover->[1]}) { $coversVerified = 0; last; }
        }
        if (!$verified || !$coversVerified
            || scalar(grep { $_->fileName eq basename($collection) }
                      $verify->members) != 1)
        {
            unlink(localName($zipFile));
            $self->_gcjavInfo('error',
                "El respaldo no supero la verificacion.\n".
                "Se conservaron las copias anteriores.");
            return;
        }

        # Keep only the 10 newest GCJav backups for this collection.
        my @old = sort { (stat($b))[9] <=> (stat($a))[9] }
                  glob(localName(File::Spec->catfile($backupDir, "GCJav_${base}_*.zip")));
        for (my $i = 10; $i < @old; $i++) { unlink $old[$i]; }

        my $count = scalar(@{$referencedCovers});
        my $portadas = $count
            ? "Coleccion y $count caratulas referenciadas verificadas."
            : "Coleccion guardada (sin caratulas referenciadas por image).";
        $self->_gcjavInfo('info',
            "Backup creado correctamente:\n$zipFile\n\n$portadas");
    }

    sub gcjavRestoreBackup
    {
        my $self = shift;
        # RC2 temporary diagnostic: append progress without changing restore logic.
        my $diagFile = File::Spec->catfile($ENV{TEMP} || File::Spec->tmpdir(),
                                         'JavKT9-RC2-restore-diagnostico.log');
        my $diag = sub {
            my ($message) = @_;
            eval {
                open(my $log, '>>', $diagFile) or die $!;
                print {$log} scalar(localtime())." | $message\n";
                close($log);
            };
        };
        $diag->('INICIO: archivo=' . ($self->{options}->file || '(ninguno)'));
        if (!$self->{options}->file)
        {
            $self->_gcjavInfo('warning', "Abre primero la colección que quieres restaurar.");
            return;
        }

        my $dlg = Gtk3::FileChooserDialog->new(
            'Restaurar copia de seguridad', $self, 'open',
            'gtk-cancel' => 'cancel', 'gtk-open' => 'ok'
        );
        $dlg->set_current_folder(localName($self->_gcjavBackupDir));
        my $filter = Gtk3::FileFilter->new;
        $filter->set_name('Backups GCJav (*.zip)');
        $filter->add_pattern('*.zip');
        $dlg->add_filter($filter);
        my $resp = $dlg->run;
        my $zipFile = ($resp eq 'ok') ? $dlg->get_filename : undef;
        $dlg->destroy;
        $diag->('ZIP elegido=' . ($zipFile || '(cancelado)'));
        return if !$zipFile;

        my $ans = $self->_gcjavShowBackupDialog(
            'warning',
            'Confirmar restauracion',
            "Se reemplazaran la coleccion abierta y sus caratulas por las "
            ."del respaldo seleccionado.\n\n"
            ."JavKT9 guarda una copia de seguridad interna antes del cambio.\n"
            ."Esta operacion afecta solo a la coleccion actualmente abierta.\n\n"
            ."¿Deseas continuar?",
            1
        );
        $diag->('CONFIRMACION: respuesta=' . (defined $ans ? $ans : '(indefinida)'));
        return if $ans ne 'yes';
        $diag->('CONFIRMACION aceptada; iniciando guardado previo');

        # Save pending edits before making the on-disk safety copy.
        # Otherwise reopening the restored collection can trigger
        # checkAndSave and overwrite the just-restored catalog.
        $self->{items}->updateSelectedItemInfoFromPanel;
        my $saved = $self->saveList;
        $diag->('GUARDADO previo: resultado=' . (defined $saved ? $saved : '(indefinido)'));
        return if !$saved;
        $self->removeUpdatedMark;
        $diag->('GUARDADO correcto; abriendo ZIP');

        my $zip = Archive::Zip->new();
        if ($zip->read(localName($zipFile)) != AZ_OK)
        {
            $self->_gcjavInfo('error', "No se pudo abrir el backup.");
            return;
        }

        $diag->('ZIP leido correctamente');
        my @gcs = grep { $_->fileName =~ /^[^\/\\]+\.gcs$/i } $zip->members;
        $diag->('GCS encontrados=' . scalar(@gcs));
        if (!@gcs)
        {
            $self->_gcjavInfo('error', "El ZIP no contiene una colección .gcs válida.");
            return;
        }

        # Older ZIP backups have no favorites: keep current favorites unchanged.
        my @favMembers = grep { $_->fileName eq 'JavKT9/person-favorites.json' }
                         $zip->members;
        $diag->('FAVORITOS en ZIP=' . scalar(@favMembers));
        if (@favMembers > 1 || (@favMembers && $favMembers[0]->isDirectory))
        {
            $self->_gcjavInfo('error', "El backup contiene favoritos duplicados o invalidos.");
            return;
        }
        my $favRoot = $ENV{LOCALAPPDATA} || $ENV{APPDATA};
        if (@favMembers && !$favRoot)
        {
            $self->_gcjavInfo('error', "No se encontro la carpeta de favoritos del usuario.");
            return;
        }
        my $favDir = $favRoot ? File::Spec->catdir(
            $favRoot, ($ENV{JAVKT9_PROFILE_DIR} || 'JavKT9')) : undef;
        my $favTarget = $favDir ? localName(
            File::Spec->catfile($favDir, 'person-favorites.json')) : undef;

        $diag->('FAVORITOS: prevalidacion superada');
        my $collection = $self->{options}->file;
        my $collectionDir = dirname($collection);
        my $imagesDir = $self->getImagesDir;

        # RC2 preflight: verify ZIP contents and every cover path BEFORE
        # replacing the catalog. A broken or malicious archive must not
        # leave the collection half-restored.
        $diag->('ZIP: iniciando validacion por extraccion');
        my ($zipVerified, $zipError) = $self->_gcjavVerifyZipMembers($zip);
        $diag->('ZIP: validacion=' . ($zipVerified ? 'correcta' : 'fallo')
             . ($zipError ? '; error=' . $zipError : ''));
        if (!$zipVerified)
        {
            $self->_gcjavInfo('error',
                "El respaldo ZIP esta danado o incompleto.\nNo se modifico la coleccion.");
            return;
        }
        $diag->('ZIP: integridad verificada; comprobando cantidad .gcs');
        if (@gcs != 1)
        {
            $self->_gcjavInfo('error',
                "El respaldo debe contener una unica coleccion .gcs.");
            return;
        }
        $diag->('ZIP: cantidad .gcs valida; comprobando rutas de caratulas, dir=' . ($imagesDir || '(ninguno)'));
        if ($imagesDir)
        {
            my $imgBase = basename($imagesDir);
            for my $member ($zip->members)
            {
                my $name = $member->fileName;
                next if $name !~ /^\Q$imgBase\E\//;
                my $rel = substr($name, length($imgBase) + 1);
                if ($rel =~ m{(?:^|/)\.\.(?:/|$)} || $rel =~ m{^/}
                    || $rel =~ /\\/ || $rel =~ /:/)
                {
                    $self->_gcjavInfo('error',
                        "El respaldo contiene una ruta de imagen no valida.\nNo se modifico la coleccion.");
                    return;
                }
            }
        }

        # RC2: a failed safety copy must abort restoration rather than
        # risking irreversible loss of the current catalog.
        $diag->('VALIDACION ZIP correcta; destino=' . localName($collection));
        my $pre = localName($collection).'.antes_restaurar';
        if (-f localName($collection) && !copy(localName($collection), $pre))
        {
            $self->_gcjavInfo('error',
                "No se pudo crear la copia de seguridad previa.\nNo se modifico la coleccion.");
            return;
        }

        $diag->('COPIA PREVIA: completada o no necesaria; ruta=' . $pre);

        # RC2 safety: never replace a collection unless its cover-image
        # directory is also present in the archive. Incomplete backups must
        # not silently destroy existing cover art.
        if ($imagesDir && -d localName($imagesDir))
        {
            my $imgBase = basename($imagesDir);
            my @images = grep { $_->fileName =~ /^\Q$imgBase\E\// && !$_->isDirectory } $zip->members;
            if (!@images)
            {
                $self->_gcjavInfo('error',
                    "El respaldo no contiene las caratulas de esta coleccion.\nNo se modifico ningun archivo.");
                return;
            }
        }

        # RC2 transactional restore: stage all files on the same volume
        # before touching the active catalog or cover directory.
        $diag->('CARATULAS: validacion previa superada; preparando temporales');
        my $stage = eval {
            tempdir('javkt9-restore-XXXXXX', DIR => localName($collectionDir),
                    CLEANUP => 0);
        };
        if (!$stage)
        {
            $self->_gcjavInfo('error', "No se pudo preparar una carpeta temporal para restaurar.");
            return;
        }
        my $stagedGcs = File::Spec->catfile($stage, 'collection.gcs');
        my $stagedImages = File::Spec->catdir($stage, 'covers');
        my $backupGcs = File::Spec->catfile($stage, 'original.gcs');
        my $backupImages = File::Spec->catdir($stage, 'original-covers');
        my $targetGcs = localName($collection);
        my $targetImages = $imagesDir ? localName($imagesDir) : undef;

        my $favStage;
        my $favOriginal;
        my $favLock;
        my $prepared = eval {
            if (@favMembers)
            {
                mkpath(localName($favDir)) unless -d localName($favDir);
                open($favLock, '>>', $favTarget.'.lock')
                    or die "No se pudo abrir el bloqueo de favoritos";
                flock($favLock, LOCK_EX)
                    or die "No se pudieron bloquear los favoritos";
                # Favorites staging must be on the favorites volume, not
                # necessarily the same disk as the collection.
                $favStage = $favTarget.'.restaurando-rc2';
                $favOriginal = $favTarget.'.antes_restaurar-rc2';
                die "Ya existe una restauracion pendiente de favoritos"
                    if -e $favStage || -e $favOriginal;
                die "No se pudieron extraer los favoritos" if
                    $favMembers[0]->extractToFileNamed($favStage) != AZ_OK;
                open(my $fh, '<:raw', $favStage)
                    or die "No se pudieron leer los favoritos";
                local $/;
                my $raw = <$fh>;
                close($fh);
                my $data = JSON::PP->new->utf8->decode($raw);
                die "Formato de favoritos invalido" unless
                    ref($data) eq 'HASH' && defined($data->{version})
                    && $data->{version} eq '1'
                    && ref($data->{actors}) eq 'HASH'
                    && ref($data->{directors}) eq 'HASH';
            }
            die "No se pudo extraer la coleccion" if
                $gcs[0]->extractToFileNamed($stagedGcs) != AZ_OK;
            if ($targetImages)
            {
                # Preserve covers not present in an older or partial backup.
                # First copy the existing tree to staging; archived covers
                # will overwrite matching staged files below.
                if (-d $targetImages)
                {
                    File::Find::find({
                        no_chdir => 1,
                        wanted => sub {
                            my $source = $File::Find::name;
                            return if $source eq $targetImages;
                            die "Enlace simbolico no admitido en caratulas: $source"
                                if -l $source;
                            my $rel = File::Spec->abs2rel($source, $targetImages);
                            my $dest = File::Spec->catfile($stagedImages, $rel);
                            if (-d $source)
                            {
                                mkpath($dest) unless -d $dest;
                                die "No se pudo crear carpeta: $dest" unless -d $dest;
                            }
                            elsif (-f $source)
                            {
                                mkpath(dirname($dest)) unless -d dirname($dest);
                                die "No se pudo crear carpeta: ".dirname($dest)
                                    unless -d dirname($dest);
                                copy($source, $dest) or
                                    die "No se pudo preservar caratula: $source";
                            }
                        }
                    }, $targetImages);
                }
                my $imgBase = basename($imagesDir);
                for my $member ($zip->members)
                {
                    my $name = $member->fileName;
                    next if $name !~ /^\Q$imgBase\E\//;
                    my $rel = substr($name, length($imgBase) + 1);
                    next if $rel eq '';
                    my $dest = File::Spec->catfile($stagedImages, split(/\//, $rel));
                    if ($member->isDirectory)
                    {
                        mkpath($dest);
                    }
                    else
                    {
                        mkpath(dirname($dest));
                        die "No se pudo extraer una caratula: $rel" if
                            $member->extractToFileNamed($dest) != AZ_OK;
                    }
                }
            }
            1;
        };
        $diag->('PREPARACION temporales: ' . ($prepared ? 'correcta' : 'FALLO ' . ($@ || 'sin detalle')));
        if (!$prepared)
        {
            my $error = $@ || 'Error al preparar el respaldo';
            rmtree($stage);
            unlink($favStage) if $favStage && -f $favStage;
            close($favLock) if $favLock;
            $self->_gcjavInfo('error',
                "No se modifico la coleccion.\n$error");
            return;
        }

        # Move the old files aside; all renames remain on the same disk.
        # On failure, restore the originals before reporting the error.
        my ($movedGcs, $movedImages, $installedGcs, $installedImages) = (0, 0, 0, 0);
        my ($movedFav, $installedFav) = (0, 0);
        my $committed = eval {
            if (-e $targetGcs)
            {
                die "No se pudo apartar la coleccion actual" unless
                    rename($targetGcs, $backupGcs);
                $movedGcs = 1;
            }
            if ($targetImages && -d $targetImages)
            {
                die "No se pudo apartar la carpeta de caratulas" unless
                    rename($targetImages, $backupImages);
                $movedImages = 1;
            }
            die "No se pudo instalar la coleccion restaurada" unless
                rename($stagedGcs, $targetGcs);
            $installedGcs = 1;
            if ($targetImages && -d $stagedImages)
            {
                die "No se pudieron instalar las caratulas restauradas" unless
                    rename($stagedImages, $targetImages);
                $installedImages = 1;
            }
            if (@favMembers)
            {
                if (-e $favTarget)
                {
                    rename($favTarget, $favOriginal)
                        or die "No se pudieron proteger los favoritos actuales";
                    $movedFav = 1;
                }
                rename($favStage, $favTarget)
                    or die "No se pudieron restaurar los favoritos";
                $installedFav = 1;
            }
            1;
        };
        $diag->('REEMPLAZO: ' . ($committed ? 'correcto' : 'FALLO ' . ($@ || 'sin detalle')));
        if (!$committed)
        {
            my $error = $@ || 'Error durante la restauracion';
            my $rollbackOk = 1;
            # Attempt every rollback step even if an earlier one fails.
            if ($installedFav && -f $favTarget)
            {
                $rollbackOk = 0 unless unlink($favTarget);
            }
            if ($movedFav)
            {
                $rollbackOk = 0 unless rename($favOriginal, $favTarget);
            }
            unlink($favStage) if $favStage && -f $favStage;
            if ($installedImages && $targetImages && -d $targetImages)
            {
                my $ok = rmtree($targetImages);
                $rollbackOk = 0 if !$ok;
            }
            if ($installedGcs && -f $targetGcs)
            {
                $rollbackOk = 0 unless unlink($targetGcs);
            }
            if ($movedGcs)
            {
                $rollbackOk = 0 unless rename($backupGcs, $targetGcs);
            }
            if ($movedImages)
            {
                $rollbackOk = 0 unless rename($backupImages, $targetImages);
            }
            # Keep the staging directory if rollback was incomplete.
            rmtree($stage) if $rollbackOk;
            close($favLock) if $favLock;
            $self->_gcjavInfo('error',
                "La restauracion fallo: $error\\n".
                ($rollbackOk
                    ? "Se recuperaron los archivos anteriores."
                    : "No se pudo completar la recuperacion automatica. ".
                      "Conserva la carpeta temporal: $stage"));
            return;
        }
        rmtree($stage);
        unlink($favOriginal) if $movedFav && -f $favOriginal;
        close($favLock) if $favLock;

        # Reload the restored file without running checkAndSave against
        # the old in-memory collection (which could overwrite the restore).
        $self->removeUpdatedMark;
        $diag->('REAPERTURA: comenzando');
        my $reopened = $self->openFile($collection, 1);
        $diag->('REAPERTURA: resultado=' . ($reopened ? 'correcto' : 'fallo'));
        if (!$reopened)
        {
            $self->_gcjavInfo('error',
                "Se restauraron los archivos, pero no se pudo abrir la colección.\n".
                "Cierra JavKT9 y abre nuevamente el archivo .gcs.");
            return;
        }
        $self->_gcjavInfo('info',
            "Backup restaurado y colección recargada correctamente.");
    }

    sub saveAs
    {
        my $self = shift;

        my $fileDialog = new GCFileChooserDialog($self->{lang}->{SaveList}, $self, 'save', 1, 1);
        $fileDialog->set_pattern_filter([$self->{lang}->{FileGCstarFiles}, '*.gcs']);
        if ($self->{options}->file)
        {
            $fileDialog->set_filename($self->{options}->file);
        }
        else
        {
            # GCJav: first save is user data, never installer data.
            my $docs = $ENV{USERPROFILE} ? File::Spec->catdir($ENV{USERPROFILE}, 'Documents')
                                         : ($ENV{HOME} || File::Spec->tmpdir());
            my $gcjavDir = File::Spec->catdir($docs, 'JavKT9');
            eval { mkpath(localName($gcjavDir)) if !-d localName($gcjavDir); };
            my $suggested = File::Spec->catfile($gcjavDir, 'Mi coleccion GCJav.gcs');
            $fileDialog->set_filename($suggested);
        }
        my $response;
        while (1)
        {
            $response = $fileDialog->run;
            if ($response eq 'ok')
            {
                my $filename = $fileDialog->get_filename;
                my $previousFile = $self->{options}->file;
                my $prevImages = $self->getImagesDir;
                $self->setFile($filename);
                # We re-generate it because it could have changed with new file name
                my $newImages = $self->getImagesDir;
                if (($prevImages ne $newImages) || ($previousFile && ($previousFile ne $filename)))
                {
                    # The last parameter is for copy. When saving a new file, we move.
                    $self->{items}->setNewImagesDirectory($newImages, $prevImages,
                                                          $previousFile ? 1 : 0);
                    $self->{items}->setPreviousFile($previousFile)
                        if ($previousFile ne $filename);
                }
                if ($self->saveList)
                {
                    $self->addFileHistory($filename);
                    $self->{options}->save;
                    $self->refreshTitle;
                    last;
                }
                else
                {
                    $self->setFile($previousFile);
                }
            }
            last if ($response ne 'ok')
        }
        $fileDialog->destroy;

        # Check if the user has cancelled the dialog without giving a filename, if so
        # return false to the save as request
        if ($response eq 'ok')
        {
            return 1;
        }
        else
        {
            return 0;
        }
    }

    sub checkAndSave
    {
        my $self = shift;

        # Return value 1 means everything is OK.
        # 0 means the user clicked cancel for save confirmation and then
        # the process should be stopped.
        if (!$self->{items}->getNbItems)
        {
            $self->removeUpdatedMark;
            return 1;
        }
        $self->{items}->updateSelectedItemInfoFromPanel;
        return 1 if !$self->{saveIsNeeded};
        if (($self->{options}->autosave) && ($self->{options}->file))
        {
            $self->saveList;
            return 1;
        }
        my $dialog = Gtk3::MessageDialog->new($self,
                                              [qw/modal destroy-with-parent/],
                                              'warning',
                                              'none',
                                              $self->{lang}->{SaveUnsavedChanges});
        my $noButton = Gtk3::Button->new($self->{lang}->{SaveDontSave});
        $dialog->add_action_widget($noButton, 'no');
        my $cancelButton = Gtk3::Button->new_from_stock('gtk-cancel');
        $dialog->add_action_widget($cancelButton, 'cancel');
        my $saveButton = Gtk3::Button->new_from_stock('gtk-save');
        $saveButton->set_can_default(1);
        $dialog->add_action_widget($saveButton, 'yes');
        $noButton->show_all;
        $cancelButton->show_all;
        $saveButton->show_all;
        $dialog->set_default_response('yes');
        $dialog->set_position('center-on-parent');
        my $response = $dialog->run();
        $dialog->destroy;

        if ($response eq 'yes')
        {
            my $saveResponse = $self->saveList;
            # If save request has returned false, we need to cancel the current operation
            return 0 if (!$saveResponse);
        }


        return 0 if $response eq 'cancel';
        $self->removeUpdatedMark;

        return 1;
    }

    sub saveList
    {
        my ($self, $self2) = @_;

        $self = $self2 if $self2;
        my $response = 'yes';
        if ($self->{options}->file)
        {
            my ($success, $error) = $self->{items}->save($self);
            if ($success)
            {
                $self->_gcjavRememberSavedCodes;
                return 1;
            }
            else
            {
                my $dialog = Gtk3::MessageDialog->new($self,
                                                      [qw/modal destroy-with-parent/],
                                                      'error',
                                                      'ok',
                                                      GCUtils::formatOpenSaveError(
                                                        $self->{lang},
                                                        $self->{options}->file,
                                                        $error
                                                      ));
                $dialog->set_position('center-on-parent');
                $dialog->run();
                $dialog->destroy ;
                return 0;
            }
        }
        else
        {
            # Run save as dialog
            my $result = $self->saveAs;
            # If result of dialog is false, user has cancelled without choosing a filename, so we return false
            # to the save request to cancel operation
            if ($result)
            {
                return 1;
            }
            else
            {
                return 0;
            }
        }
    }

    sub selectFirst
    {
        my $self = shift;

        $self->{items}->display($self->{items}->select(-1));
    }

    sub removeSearch
    {
        my ($self, $noRefresh) = @_;

        $self->setFilter('', '', $noRefresh);
        # Clear search mode
        $self->{filterSearch}->setMode;
        $self->{toolbar}->removeSearch
            if $self->{toolbar};
    }

    sub search
    {
        my ($self, $self2, $value) = @_;

        $self = $self2 if ($self2 ne 'all') && ($self2 ne 'displayed');
        $self->{items}->updateSelectedItemInfoFromPanel;
        $self->{items}->displayCurrent;
        my $type = 'all';
        $type = $value if ($self != $self2);

        $self->getDialog('Search')->show;

        my $info = $self->getDialog('Search')->search;
        return if ! $info;

        $self->{menubar}->selectAll if $type eq 'all';
        $self->setSearch($info);
    }

    sub advancedSearch
    {
        my $self = shift;

        my $dialog = $self->getDialog('AdvancedSearch');
        $dialog->initSearch($self->{filterSearch}->getCurrentSearch);
        $dialog->show;
        my $info = $dialog->search;
        return if ! $info;
        $self->setSearchWithTypes(info => $info,
                                  mode => $dialog->getMode,
                                  case => $dialog->getCase,
                                  ignoreDiacritics => $dialog->getIgnoreDiacritics);
    }

    sub addUserFilter
    {
        my ($self, $filter) = @_;

        $self->{model}->addUserFilter($filter);
        $self->{menubar}->createUserFilters($self->{model});
        $self->{toolbar}->createUserFilters($self->{model});
    }

    sub saveCurrentSearch
    {
        my $self = shift;

        my $dialog = $self->getDialog('AdvancedSearch');
        $dialog->initSearch($self->{filterSearch}->getCurrentSearch);
        $dialog->saveSearch;
        $self->markAsUpdated;
    }

    sub editSavedSearches
    {
        my $self = shift;

        my $dialog = $self->getDialog('UserFilters');
        $self->{model}->saveUserFilters;
        $dialog->setModel($self->{model});
        if ($dialog->show)
        {
            $self->{model}->setUserFilters($dialog->getUserFilters);
            $self->{model}->deleteUserFilters($dialog->getDeletedFilters);
            $self->{menubar}->createUserFilters($self->{model});
            $self->{toolbar}->createUserFilters($self->{model});
            $self->markAsUpdated;
        }
    }

    sub showBorrowed
    {
        my $self = shift;

        $self->{items}->updateSelectedItemInfoFromPanel;
        $self->getDialog('Borrowed')->setList($self->{items}, $self->{model});
        $self->getDialog('Borrowed')->show;
    }

    sub export
    {
        my ($self, $exporter) = @_;

        $self->getDialog('Export')->setModule($exporter);
        $self->getDialog('Export')->show;
    }

    sub import
    {
        my ($self, $importer) = @_;

        $self->getDialog('Import')->setModule($importer);
        $self->getDialog('Import')->show;
    }

    sub importWithDetect
    {
        my ($self, $file, $realPath) = @_;

        return 1 if (! $file);
        if (!$realPath)
        {
            $file =~ s/^file:\/\/(.*)\W*$/$1/;
            $file =~ s/^\/// if ($^O =~ /win32/i);
        }

        foreach my $importer(@GCImport::importersArray)
        {
            my $current = $importer->getSuffix;
            next if !$current;
            if ($importer->isa('GCImport::GCImporterFolder') && -d localName($file))
            {
                $self->setWaitCursor($self->{lang}->{StatusGetInfo});
                my %options;
                my $dialog = $self->getDialog('Import');
                $dialog->setModule($importer);
                $dialog->{file}->setValue($file);
                $dialog->show;
                $self->restoreCursor();
                return 1;
            }
            elsif ($file =~ /$current$/)
            {
                $self->setWaitCursor($self->{lang}->{StatusGetInfo});
                my %options;
                $options{parent} = $self;
                $options{newList} = undef;
                $options{file} = $file;
                $options{lang} = $self->{lang};
                $importer->process(\%options);
                $self->restoreCursor();
                return 1;
            }
        }
        return 0;
    }

    sub optionsError
    {
        my ($self, $type, $errmsg) = @_;

        my $msg;
        if ($type eq 'open')
        {
            $msg = $self->{lang}->{OptionsOpenError};
        }
        elsif ($type eq 'create')
        {
            $msg = $self->{lang}->{OptionsCreateError};
        }
        else
        {
            $msg = $self->{lang}->{OptionsSaveError};
        }

        my $dialog = Gtk3::MessageDialog->new($self,
                                              [qw/modal destroy-with-parent/],
                                              'error',
                                              'ok',
                                              $msg.$self->{options}->{file}."\n$errmsg");

        $dialog->set_position('center-on-parent');
        $dialog->run();
        $dialog->destroy ;

        $self->destroy;
    }

    sub checkImagesDirectory
    {
        my ($self, $withDialog) = @_;

        my $error = 0;
        my $imagesDir = $self->getImagesDir;
        if ( ! -e localName($imagesDir))
        {
            eval {mkpath localName($imagesDir)};
            $error = 1 if (! -e localName($imagesDir)) && (-e localName($self->{options}->file));
        }
        else
        {
            #$error = 1 if !( -d _ && -r _ && -w _ && -x _ )
            # _ cannot be used when filetest access is on
            $error = 1 if !( -d localName($imagesDir) && -r localName($imagesDir) && -w localName($imagesDir) && -x localName($imagesDir));
        }
        if ($error)
        {
            my $itemsImagesDir = '';
            $itemsImagesDir = $self->{items}->getInformation->{images}
                if $self->{items};
            if ($itemsImagesDir)
            {
                # Problem was because of a specific image dir, we clear it
                $self->{items}->getInformation->{images} = '';
                # And we check again
                $error = $self->checkImagesDirectory(0);
            }
        }
        return $error if !$withDialog;
        if ($error)
        {
            $self->{splash}->hide if $self->{splash};
            my $fileDialog = new GCFileChooserDialog($self->{lang}->{FileChooserOpenDirectory}, $self, 'select-folder');
            my  $errorDialog = Gtk3::MessageDialog->new($self,
                                                       [qw/modal destroy-with-parent/],
                                                       'error',
                                                       'ok',
                                                       $self->{lang}->{ImageError});

            $errorDialog->set_position('center-on-parent');
            $fileDialog->set_filename($imagesDir);
            my $response;
            do
            {
                $errorDialog->run();
                $errorDialog->hide();
                $response = '';
                $response = $fileDialog->run;
                exit 1 if $response ne 'ok';
                $self->{options}->images($fileDialog->get_filename);
            } while ($self->checkImagesDirectory(0));
            $errorDialog->destroy;
            $fileDialog->destroy;
        }
        return $error;
    }

    sub setFile
    {
        my ($self, $filename) = @_;

        $self->{options}->file($filename);
        $self->{menubar}->setAddBookmarkActive($filename ne '');
    }

    sub refreshTitle
    {
        my $self = shift;

        my $name = '';
        if ($self->{options}->file)
        {
            $name = $self->{items}->getInformation->{name}
                if $self->{items};
            $name ||= basename($self->{options}->file);
        }
        else
        {
            $name = $self->{lang}->{UnsavedCollection};
        }
        $self->{windowTitle} = $name.' - JavKT9';
        $self->_gcjavSetWindowTitle($self->{windowTitle});
    }

    sub properties
    {
        my $self = shift;

        my $prevImages = $self->getImagesDir;

        my $dialog = $self->getDialog('Properties');
        $dialog->setProperties($self->{items}->getInformation,
                               $self->{options}->file,
                               $self->{items}->getNbItems);
        if ($dialog->show)
        {
            $self->{items}->setInformation($dialog->getProperties);
            $self->checkDefaultImage;
            $self->refreshTitle;
            # We check if it has changed
            my $newImages = $self->getImagesDir;
            if ($prevImages ne $newImages)
            {
                # Here we want to move pictures
                $self->{items}->setNewImagesDirectory($newImages, $prevImages, 0);
            }
            $self->checkSpellChecking;
            $self->markAsUpdated;
        }
    }

    sub markAsUpdated
    {
        my $self = shift;

        $self->{gcjavDirtyRevision} = ($self->{gcjavDirtyRevision} || 0) + 1;
        $self->{saveIsNeeded} = 1;
        $self->_gcjavSetWindowTitle('*'.$self->{windowTitle});
        $self->{menubar}->setSaveActive(1);
        $self->{toolbar}->setSaveActive(1);
    }

    sub removeUpdatedMark
    {
        my $self = shift;

        # Successful saves and explicit discard invalidate provisional state.
        $self->_gcjavClearPendingDuplicate;
        $self->{saveIsNeeded} = 0;
        $self->_gcjavSetWindowTitle($self->{windowTitle});
        $self->{menubar}->setSaveActive(0);
        $self->{toolbar}->setSaveActive(0);

        return if (! defined $self->{model});

        # Make sure the panel status is resetted
        for my $field (@{$self->{model}->{fieldsNotFormatted}})
        {
            $self->{panel}->{$field}->resetChanged
                if $self->{panel}->{$field};
        }
        $GCGraphicComponent::somethingChanged = 0;
    }

    sub refreshFilters
    {
        my $self = shift;

        $self->{menubar}->refreshFilters;
    }

    sub setWaitCursor
    {
        my ($self, $message) = @_;

        $self->setStatus($message);
        $self->get_window->set_cursor(Gtk3::Gdk::Cursor->new('watch'));
        GCUtils::updateUI;
    }
    sub restoreCursor
    {
        my $self = shift;

        $self->restoreStatus;
        $self->get_window->set_cursor(Gtk3::Gdk::Cursor->new('left_ptr'));
        GCUtils::updateUI;
    }

    sub setFilter
    {
        my ($self, $filter, $parameter, $noRefresh) = @_;

        $self->{filterSearch}->setFilter($filter, $parameter,
                                         $self->{model}->getFilterType($filter),
                                         $self->{model});
        $self->filter(1) unless $noRefresh;
    }

    sub setQuickSearch
    {
        my ($self, $field, $value) = @_;

        my $isNumeric = ($self->{model}->{fieldsInfo}->{$field}->{type} eq 'number');
        $self->{filterSearch}->clear;
        $self->{filterSearch}->setFilter($field, $value,
                                         ['contain', $isNumeric, undef],
                                         $self->{model});
        $self->filter(1);
    }

    sub setSearch
    {
        my ($self, $info) = @_;

        $self->{filterSearch}->clear;
        $self->{filterSearch}->setFilter($_,
                                         $info->{$_},
                                         $self->{model}->getFilterType($_),
                                         $self->{model})
            foreach (keys %$info);
        $self->filter(1);
    }

    sub setSearchWithTypes
    {
        my ($self, %searchParameters) = @_;

        $self->{filterSearch}->clear;
        $self->{filterSearch}->setMode($searchParameters{mode});
        $self->{filterSearch}->setCase($searchParameters{case});
        $self->{filterSearch}->setIgnoreDiacritics($searchParameters{ignoreDiacritics});
        foreach (@{$searchParameters{info}})
        {
            $self->{filterSearch}->setFilter($_->{field},
                                             $_->{value},
                                             $_->{filter},
                                             $self->{model},
                                             1);
        }
        $self->filter(1);
    }

    sub checkPanelVisibility
    {
        my $self = shift;

        if ($self->{itemsView}->getNbItems)
        {
            $self->{panel}->show;
        }
        else
        {
            $self->{panel}->hide(1);
        }
    }

    sub filter
    {
        my ($self, $refresh, $splash) = @_;

        $self->{filterSearch}->setModel($self->{model});
        my $current = $self->{itemsView}->setFilter($self->{filterSearch},
                                                    $self->{items}->getItemsListFiltered,
                                                    $refresh,
                                                    $splash);
        $self->{items}->display($current);
        $self->{itemsView}->select($current, 1);

        $self->checkPanelVisibility;

        $self->setNbItems;
    }

    sub reloadDone
    {
        my ($self, $noFilter, $splash) = @_;

        my $reloadOnDone = $self->{initializing};
        my $needFilter = ! ($reloadOnDone || $noFilter);
        if ($self->{itemsView})
        {
            $self->{itemsView}->setSortOrder(undef, $splash, $needFilter);
            $self->{itemsView}->done($splash, $reloadOnDone);
        }
        $self->filter(1, $splash) if $needFilter;
        $self->setNbItems;
    }

    sub getDialog
    {
        my ($self, $name) = @_;

        if ($name eq 'PluginsAsk')
        {
            $self->{PluginsAskDialog} = new GCPluginsDialog($self)
                if !$self->{PluginsAskDialog};
        }
        elsif ($name eq 'MultiSite')
        {
            $self->{MultiSiteDialog}->{$self->{model}->getName} = new GCMultiSiteDialog($self, $self->{model})
                if !$self->{MultiSiteDialog}->{$self->{model}->getName};
            return $self->{MultiSiteDialog}->{$self->{model}->getName};
        }

        elsif ($name eq 'MultiSitePerField')
        {
            $self->{MultiSitePerFieldDialog}->{$self->{model}->getName} = new GCMultiSitePerFieldDialog($self, $self->{model},1)
                if !$self->{MultiSitePerFieldDialog}->{$self->{model}->getName};
            return $self->{MultiSitePerFieldDialog}->{$self->{model}->getName};
        }
        elsif ($name eq 'About')
        {
            $self->{AboutDialog} = new GCAboutDialog($self, $self->{version})
                if ! $self->{AboutDialog};
        }
        elsif ($name eq 'Models')
        {
            $self->{ModelsDialog} = new GCModelsDialog($self,
                                                       $self->{modelsFactory},
                                                       1)
                if ! $self->{ModelsDialog};
        }
        else
        {
            my $className = 'GC'.$name.'Dialog';
            if (! $self->{$name.'Dialog'})
            {
                $self->{$name.'Dialog'} = new $className($self);
                # Actually Plugins, Export and Import don't need the parameter, but
                # it has no impact and make the code more simple
                $self->{$name.'Dialog'}->setModel($self->{model})
                    if $name =~ /^(AdvancedSearch|Search|Options|QueryReplace|Plugins|Export|Import)$/
                    && $self->{model};
            }
        }

        return $self->{$name.'Dialog'};
    }

    sub options
    {
        my ($self, $self2,$tabToShow) = @_;

        $self = $self2 if $self2;
        my $transform = $self->{options}->transform;
        my $articles = $self->{options}->articles;
        my $formats = $self->{options}->formats;
        my $layout = $self->{model}->{preferences}->layout;
        my $panelStyle = $self->{options}->panelStyle;
        my $toolbar = $self->{options}->toolbar;
        my $toolbarPosition = $self->{options}->toolbarPosition;
        my $prevImages = $self->getImagesDir;
        my $expandersMode = $self->{options}->expandersMode;
        my $dateFormat = $self->{options}->dateFormat;
        my $spellCheck = $self->{options}->spellCheck;
        my $imageEditor = $self->{options}->imageEditor;
        my $programs = $self->{options}->programs;
        my $useStars = $self->{options}->useStars;

        $self->savePreferences;

        $self->getDialog('Options')->show($tabToShow);
        my $newImages = $self->getImagesDir;
        if ($prevImages ne $newImages)
        {
            # Here we want to move pictures
            $self->{items}->setNewImagesDirectory($newImages, $prevImages, 0);
            $self->markAsUpdated;
        }

        $self->checkTransform
            if ($self->{options}->articles ne $articles)
            || ($self->{options}->transform != $transform);

        # Need to reload the panel if the layout or style has changed
        $self->changePanel(0,0)
            if ($self->{model}->{preferences}->layout ne $layout)
            || ($self->{options}->panelStyle ne $panelStyle)
            || ($self->{options}->useStars ne $useStars);

        $self->{panel}->setExpandersMode($self->{options}->expandersMode)
            if $expandersMode ne $self->{options}->expandersMode;

        if ($dateFormat ne $self->{options}->dateFormat)
        {
            GCDates::setDateFormat($self->{options}->dateFormat);   # format for date/time functions
            $self->{panel}->setDateFormat($self->{options}->dateFormat);

            # TODO We could optimize this with a method setDateFormat on
            # items view that would only change what needed
            if  ($self->{itemsView}                                 # We have a view
                && ($self->{itemsView}->isUsingDate)                # It uses the date format
                && (!$self->getDialog('Options')->{viewChanged}))   # And we didn't already change it
            {
                $self->setItemsList(0, 1);                          # Then we re-create it
            }
        }

        if ($spellCheck ne $self->{options}->spellCheck)
        {
            $self->checkSpellChecking;
        }

        $self->checkToolbarPosition
            if ($self->{options}->toolbarPosition ne $toolbarPosition) || ($self->{options}->toolbar ne $toolbar);

        $self->{menubar}->setDisplayToolbarState($self->{options}->toolbar == 0 ? 0 : 1)
            if $self->{options}->toolbar != $toolbar;

        $self->checkPlugin;
        GCUtils::configureHTTP($self->{options}->{options});
        $self->checkView;
    }

    sub displayOptions
    {
        my ($self, $self2) = @_;

        $self = $self2 if $self2;

        my $dialog = $self->getDialog('DisplayOptions');
        my $hidden = $self->{model}->{preferences}->hidden;
        $dialog->show;
        if ($self->{model}->{preferences}->hidden ne $hidden)
        {
            $self->checkPanelContent;
            $self->markAsUpdated
                if $self->{model}->isInline;
        }
    }

    sub toolbarOptions
    {
        my ($self, $self2) = @_;

        $self = $self2 if $self2;

        my $dialog = $self->getDialog('ToolbarOptions');
        if ($dialog->show eq 'ok')
        {
            $self->removeToolbar;
            $self->{toolbar}->destroy;
            $self->{toolbar} = GCToolBar->new($self);
            $self->{toolbar}->setModel($self->{model})
                if $self->{model};
            $self->checkToolbarOptions;
            $self->checkToolbarPosition(1);
        }
    }

    sub getUserModelsDirError
    {
        my $self = shift;

        return $self->{lang}->{ErrorModelUserDir}
              .$self->{modelsFactory}->{persoDirectory};
    }

    sub setCurrentModel
    {
        my ($self, $model) = @_;

        $model = 'GCfilms' if ! $model;
        $self->savePreferences;
        $self->{model}->save if $self->{model} && (ref($self->{model}) ne 'HASH');
        if ((ref $model) =~ /GCModelLoader/)
        {
            $self->{model} = $model;
        }
        else
        {
            $self->{model} = $self->{modelsFactory}->getModel($model)
        }
        if (!$self->{model})
        {
            return 0;
        }
        # JAVkt9 P11.7: nunca conservar una agrupacion previa en las preferencias.
        $self->{model}->{preferences}->groupBy('')
            if $self->{model}->{preferences};
        $self->{items}->initModel($self->{model});
        return 1;
    }

    sub preloadModel
    {
        my ($self, $model) = @_;

        # Preload the model into the factory cache
        $self->{modelsFactory}->getModel($model);
    }

    sub setCurrentModelFromInline
    {
        my ($self, $container) = @_;

        my $model = GCModelLoader->newFromInline($self, $container);
        $self->setCurrentModel($model);
    }

    sub addFieldsToDefaultModel
    {
        my ($self, $inlineModel) = @_;

        my $model = GCModelLoader->newFromInline($self, {inlineModel => $inlineModel, defaultModifier => 1});
        $self->{model}->addFields($model);
        $self->notifyModelChange;
    }

    sub setGrouping
    {
        my ($self, $field) = @_;

        # Automatically switch to detailed list if the current one is text list
        $self->{options}->view(2)
            if $self->{options}->view == 0;
        $self->{model}->{preferences}->groupBy($field);
        $self->setItemsList(0);
    }

    sub setLock
    {
        my ($self, $value) = @_;

        $self->{items}->setLock($value);
        $self->{panel}->changeState($self->{panel}, $value);
        $self->markAsUpdated;
    }

    sub notifyModelChange
    {
        my ($self, $modelUpdated) = @_;

        # Might need to recreate the Tonight window
        $self->{remakeItemWindow}->{random} = 1
                   if exists($self->{itemWindow}->{random});
        $self->{remakeItemWindow}->{item} = 1
                   if exists($self->{itemWindow}->{item});
        $self->{remakeItemWindow}->{defaultValues} = 1
                   if exists($self->{itemWindow}->{defaultValues});

        # Update strings to reflect model change
        $self->GCLang::updateModelSpecificStrings;

        #We deactivate some updates
        my $previousInitializing = $self->{initializing};
        $self->{initializing} = 1;
        $self->checkDefaultImage;
        $self->setItemsList(1, 1);
        $self->getDialog('DisplayOptions')->createContent($self->{model});
        $self->changePanel(1, $modelUpdated);
        if (%{$self->{panel}})
        {
            $self->{panel}->createContent($self->{model});
            $self->{panel}->deactivate if $self->{items}->getLock;
        }
        $self->{menubar}->setModel($self->{model});
        $self->{toolbar}->setModel($self->{model});
        # Update strings in dialogs if needed
        $self->updateDialogStrings;
        $self->checkToolbarOptions;

        $self->getDialog('Search')->setModel($self->{model})
            if $self->{SearchDialog};
        $self->getDialog('AdvancedSearch')->setModel($self->{model})
            if $self->{AdvancedSearchDialog};
        $self->getDialog('Options')->setModel($self->{model})
            if $self->{OptionsDialog};
        $self->getDialog('QueryReplace')->setModel($self->{model})
            if $self->{QueryReplaceDialog};
        $self->getDialog('Plugins')->setModel
            if $self->{PluginsDialog};
        $self->getDialog('ImportFields')->setModel($self->{model})
            if $self->{ImportFieldsDialog};
        $self->getDialog('Export')->setModel
            if $self->{ExportDialog};
        $self->getDialog('Import')->setModel
            if $self->{ImportDialog};

        $self->checkPlugin;

        $self->{initializing} = $previousInitializing;
    }

    sub updateDialogStrings
    {
        my $self = shift;

        # Update model-specific text strings in dialog boxes
        $self->getDialog('Properties')->{info}->{itemsLabel}->set_label($self->{lang}->{PropertiesItemsNumber});
        $self->getDialog('Borrowed')->set_title($self->{lang}->{BorrowedTitle});
        $self->getDialog('Borrowed')->{returned}->get_children->set_label($self->{lang}->{PanelReturned});
        $self->getDialog('Borrowed')->{display}->get_children->set_label($self->{lang}->{BorrowedDisplayInPanel});
        $self->getDialog('Search')->set_title($self->{lang}->{SearchTitle});
        $self->getDialog('AdvancedSearch')->set_title($self->{lang}->{SearchTitle});
    }

    sub editModel
    {
        my $self = shift;

        my $dialog = $self->getDialog('ModelsSettings');
        my $isPersonal = $self->{model}->isPersonal;
        $dialog->setPersonalMode($isPersonal);
        $dialog->setDescription($self->{model}->getDescription);
        if ($isPersonal)
        {
            $dialog->initFields($self->{model}->getOriginalCollection->{fields}->{field},
                                $self->{model}->getGroups,
                                $self->{model}->getCommonFields,
                                $self->{model}->{hasLending},
                                $self->{model}->{hasTags});
            $dialog->initFilters($self->{model}->{filters});
        }
        else
        {
            $dialog->initFields($self->{model}->getAddedFields,
                                $self->{model}->getAddedGroups);
        }
        if ($dialog->show)
        {
            $self->markAsUpdated;
            if ($isPersonal)
            {
                my $file;
                ($self->{model}->{collection}->{description}, $self->{model}->{collection}->{name}, $file)
                 = $dialog->getName;

                my %fields = (
                    id => $dialog->getIdField,
                    title => $dialog->getTitleField,
                    cover => $dialog->getCoverField,
                    play => $dialog->getPlayField,
                );
                $self->{model}->setOptions(\%fields, 'no.png');
                $self->{model}->setGroups($dialog->getGroups);
                $self->{model}->setFields($dialog->{fields}, $dialog->hasLending, $dialog->hasTags);
                $self->{model}->setFilters($dialog->getFilters($self->{model}->{fieldsInfo}));
                if ($self->{model}->{collection}->{name})
                {
                    $self->{model}->saveToFile($file);
                    # This is done twice, because the 1st time the model thought it is online
                    $self->{model}->loadPreferences;
                }
            }
            else
            {
                $self->{model}->updateAddedFields($dialog->{fields}, $dialog->getGroups);
            }
            $self->{items}->initModel($self->{model}, 1);
            $self->reloadList;
        }
    }

    sub borrowers
    {
        my ($self, $self2) = @_;

        $self = $self2 if $self2;

        $self->getDialog('Borrowers')->show;
        $self->checkBorrowers;
        # Some models could use the borrower as a filter
        # TODO only refresh filters when needed (see previous line)
        $self->refreshFilters;
    }

    sub queryReplace
    {
        my ($self, $self2) = @_;

        $self = $self2 if $self2;

        if ($self->getDialog('QueryReplace')->show)
        {
            $self->{items}->queryReplace($self->getDialog('QueryReplace')->{field},
                                         $self->getDialog('QueryReplace')->{oldValue},
                                         $self->getDialog('QueryReplace')->{newValue},
                                         $self->getDialog('QueryReplace')->{caseSensitive});
            $self->markAsUpdated;
        }
    }

    sub about
    {
        my $self = shift;

        $self->getDialog('About')->show;
    }

    sub stats
    {
        my $self = shift;

        my $dialog = $self->getDialog('Stats');
        (my $title = $self->{windowTitle}) =~ s/ - GCstar$//;
        $dialog->setData($self->{model}, $self->{items}->getItemsListFiltered($self->{filterSearch}->getCurrentSearch), $title);
        $dialog->show;
    }

    sub showDependencies
    {
        my $self = shift;

        $self->getDialog('Dependencies')->show;
    }

    sub showAllPlugins
    {
        my $self = shift;

        $self->getDialog('AllPlugins')->show;
    }

    sub help
    {
        my ($self, $self2) = @_;
        $self = $self2 if $self2;

        my $exe = File::Spec->catfile(
            $ENV{GCJAV_ROOT}, 'JavKT9.exe');

        my $rc = system { $exe } $exe, '--open-manual';

        if ($rc != 0)
        {
            my $dialog = Gtk3::MessageDialog->new(
                $self, [qw/modal/], 'error', 'ok',
                'No se pudo abrir el manual de JavKT9.');
            $dialog->run;
            $dialog->destroy;
        }
    }

    sub reportBug
    {
        my ($self, $self2, $subject, $message) = @_;

        $self = $self2 if $self2;

        my %topicIds = (
            EN => '4',
            FR => '9'
        );

        my $id = $topicIds{$self->{options}->lang} || $topicIds{EN};

        my $url;
        my $subjectEncoded = Encode::encode("UTF-8",$subject);
        my $messageEncoded = Encode::encode('UTF-8',$message);
        $url = 'https://gitlab.com/GCstar/GCstar/-/issues/new?issue[title]='.uri_escape($subjectEncoded).'&issue[description]='.uri_escape($messageEncoded);
        $url =~ s/\(/%28/g;
        $url =~ s/\)/%29/g;
        $self->launch($url, 'url');
    }

    sub playItem
    {
        my $self = shift;

        my $field = $self->{model}->{commonFields}->{play};
        my $format = $self->{model}->{fieldsInfo}->{$field}->{format};
        $self->launch($self->{panel}->$field, $format);
    }

    sub launch
    {
        my ($self, $file, $format, $withParams, $windowParent) = @_;

        $format ||= 'program';
        # Web links use a separate Windows opener. Collection/plugin text
        # must never enter the legacy shell command below.
        if ($^O eq 'MSWin32' && $format eq 'url')
        {
            my $browser = $self->{options}->programs eq 'user'
                ? $self->{options}->browser : undef;
            my $result = GCJavExternalOpen::open_web($file,$browser);
            if ($result ne 'opened')
            {
                my $lang = $self->{options}->lang || '';
                my $es = $lang =~ /^(?:es(?:[_-]|$)|spanish)/i;
                my %messages = (
                    invalid_url => $es
                        ? 'Enlace no válido. Solo se permiten direcciones web HTTP y HTTPS.'
                        : 'Invalid link. Only HTTP and HTTPS web addresses are allowed.',
                    invalid_browser => $es
                        ? 'Navegador no válido. Seleccione un archivo .exe local en las preferencias.'
                        : 'Invalid browser. Select a local .exe file in preferences.',
                    open_failed => $es
                        ? 'No se pudo abrir el enlace en el navegador.'
                        : 'Could not open the link in the browser.',
                );
                my $dialog = Gtk3::MessageDialog->new(
                    $windowParent || $self, [qw/modal destroy-with-parent/],
                    'warning', 'ok', $messages{$result} || $messages{open_failed});
                $dialog->run;
                $dialog->destroy;
                return;
            }
            $self->_afterExternalLaunch;
            return 1;
        }
        my $command;
        # For image, we have an internal viewer
        if ($format eq 'image')
        {
            $file = GCUtils::getDisplayedImage($file, '', $self->{options}->file);
            my $dialog = new GCImageDialog($self, $file, $windowParent);
            $dialog->show;
            $dialog->destroy;

            if ((exists $self->{itemWindow}->{item}) && ($self->{itemWindow}->{item}->get_visible))
            {
                $self->{itemWindow}->{item}->showMe;
            }
            return;
        }
        elsif ($format eq 'program')
        {
           if ($^O =~ /win32/i)
            {
                # Encode filename to work with foreign characters
                $file = Encode::encode("iso-8859-1", $file);

                if ($withParams)
                {
                    $command = $file;
                }
                else
                {
                    $file =~ s/([^\\])"/$1\\"/g;
                    $command = '"'.$file.'"';
                }
            }
            else
            {
                $command = $file;
            }
        }
        else
        {
            # For the other ones, we use external programs

            if ($self->{options}->programs eq 'user')
            {
                $command = $self->{options}->browser if $format eq 'url';
                $command = $self->{options}->player if $format eq 'video';
                $command = $self->{options}->audio if $format eq 'audio';
            }

            # If using system default programs, or user has not overriden system default
            if (( $self->{options}->programs eq 'system' ) || ( !$command ))
            {
                $command = ($^O =~ /win32/i) ? ''
                         : ($^O =~ /macos/i) ? '/usr/bin/open'
                         :                     'xdg-open';
            }

            if ($file && ($format ne 'url'))
            {
                if ($file !~ /^(http|ftp)/)
                {
                    my $dialog;

                    # Encode filename to work with foreign characters under Win32
                    $file = Encode::encode("iso-8859-1", $file) if ($^O =~ /win32/i);

                    while (! -e localName($file))
                    {
                        if (!$dialog)
                        {
                            $dialog = Gtk3::MessageDialog->new($self,
                                                                [qw/modal destroy-with-parent/],
                                                                'warning',
                                                                'none',
                                                                $self->{lang}->{PlayFileNotFound}."\n\n".$file);
                            my $cancelButton = Gtk3::Button->new_from_stock('gtk-cancel');
                            $dialog->add_action_widget($cancelButton, 'cancel');
                            my $retryButton = Gtk3::Button->new($self->{lang}->{PlayRetry});
                            $retryButton->set_can_default(1);
                            $dialog->add_action_widget($retryButton, 'yes');
                            $cancelButton->show_all;
                            $retryButton->show_all;
                            $dialog->set_default_response('yes');
                            $dialog->set_position('center-on-parent');
                        }
                        my $response = $dialog->run;
                        last if $response eq 'cancel';
                    }
                    $dialog->destroy if $dialog;
                    return if ! -e localName($file);
                }
            }

            if ($^O =~ /win32/i)
            {
                $command = '"'.$command.'"' if $command;
                $file =~ s/([^\\])"/$1\\"/g;
                $command .= ' "'.$file.'"';
            }
            else
            {
                $file =~ s/([^\\])"/$1\\"/g;
                #"
                $command .= ' "'.$file.'"';
            }

        }

        return if !$command;
        # Finalize the command line
        if ($^O =~ /win32/i)
        {
            system("start \"\" $command");
        }
        else
        {
            system "$command &";
        }
        $self->_afterExternalLaunch;
    }

    sub _afterExternalLaunch
    {
        my ($self) = @_;
        if ($ENV{GCS_SET_FAVOURITE_AFTER_PLAY})
        {
            my $current = $self->{panel}->favourite;
            $self->{panel}->favourite($current ? 0 : 1);
            $self->{items}->updateSelectedItemInfoFromPanel(1);
        }
    }

    sub sendBorrowerEmail
    {
        my ($self, $info) = @_;

        $self->{mailer} = new GCMailer($self) if ! $self->{mailer};
        $self->{mailer}->sendBorrowerEmail($info);
    }

    sub extractInfo
    {
        my ($self, $file, $panel) = @_;

        my $infoExtractor = $self->{model}->getExtracter($self, $file, $panel, $self->{model});
        my $dialog = new GCExtractDialog($self, $self->{model}, $infoExtractor);
        $dialog->setInfo($infoExtractor, $panel);
        $dialog->show;
    }

    sub setStatus
    {
        my ($self, $status) = @_;

        $self->{status}->push(1, $status) if ($self->{status});
    }

    sub restoreStatus
    {
        my $self = shift;

        $self->{status}->pop(1);
    }

    sub setNbItems
    {
        my $self = shift;
        my $nbSelected = shift;

        return if !$self->{itemsView};
        my $number = $self->{itemsView}->getNbItems;
        my $status = " $number ".$self->{model}->getDisplayedItems($number);
        $status .= ( $nbSelected ? " ($nbSelected)" : " (1)" )
            if $number;
        $self->setStatus($status);
    }

    sub updateSelectedItemInfoFromGivenPanelAndSelect
    {
        my ($self, $panel, $idx) = @_;

        $self->{items}->updateSelectedItemInfoFromGivenPanel($panel);
        $self->{items}->displayInPanel($self->{panel}, $idx);
        #Init combo boxes
        foreach(@{$self->{model}->{fieldsHistory}})
        {
            $self->{panel}->{$_}->setValues($panel->getValues($_));
        }
    }

    sub display
    {
        my ($self, @idx) = @_;

        if ($self->{items}->display(@idx))
        {
            $self->setNbItems;
        }
    }

    sub getItemWindow
    {
        my ($self, $type) = @_;

        my $created = 0;

        if ((! exists $self->{itemWindow}->{$type}) || ($self->{remakeItemWindow}->{$type}))
        {
            $self->{itemWindow}->{$type}->destroy
                if exists $self->{itemWindow}->{$type};

            $self->{itemWindow}->{$type} =
                ($type eq 'item')          ? new GCItemWindow($self, "") :
                ($type eq 'random')        ? new GCRandomItemWindow($self, "") :
                ($type eq 'defaultValues') ? new GCDefaultValuesWindow($self, "") :
                                             undef;
              $created = 1;
              $self->{remakeItemWindow}->{$type} = 0
        }

        my $window = $self->{itemWindow}->{$type};

        if ($created && $self->{options}->exists('itemWindowWidth'))
        {
            $window->set_default_size(
                $self->{options}->itemWindowWidth,
                $self->{options}->itemWindowHeight
            );
        }

        if ($self->{previousWindowPosition})
        {
            $window->move($self->{previousWindowPosition}->{x},
                          $self->{previousWindowPosition}->{y});
        }
        $window->{panel}->setBorrowers;
        $window->{panel}->disableBorrowerChange;

        return $window;
    }

    sub saveItemWindowSettings
    {
        my ($self, $window) = @_;

        my ($width, $height) = $window->get_size;
        $self->{options}->itemWindowWidth($width);
        $self->{options}->itemWindowHeight($height);

        ($self->{previousWindowPosition}->{x}, $self->{previousWindowPosition}->{y})
            = $window->get_position;
    }

    sub displayInWindow
    {
        my ($self, $idx, $type, $select) = @_;

        $type ||= 'item';

        my $title = $self->{items}->getTitle($idx);

        my $window = $self->getItemWindow($type);
        $window->setTitle($title);

        $self->{items}->displayInPanel($window->{panel}, $idx);
        $window->{panel}->selectTitle if $select;

        my $code = $window->show;

        if (($type eq 'item') && ($code eq 'ok'))
        {
            $self->updateSelectedItemInfoFromGivenPanelAndSelect($window->{panel}, $idx);
            $self->refreshFilters;
        }

        $self->saveItemWindowSettings($window);

        $window->hide;

        return $code;
    }

    sub randomItem
    {
        my ($self) = @_;

        my @tmpArray = undef;
        $self->{items}->updateSelectedItemInfoFromPanel;

        my $message = '';

        #Initialize items array.
        $self->{randomPool} = [];
        my $realId = 0;
        my $filterSearch = new GCFilterSearch;
        foreach my $filter(@{$self->{model}->{random}})
        {
            $filterSearch->setFilter($filter->{field},
                                     $filter->{value},
                                     [$filter->{comparison}, $filter->{numeric}],
                                     $self->{model});
        }

        foreach (@{$self->{items}->getItemsListFiltered})
        {
            if ($filterSearch->test($_))
            {
                $_->{realId} = $realId;
                push @{$self->{randomPool}}, $_;
            }
            $realId++;
        }

        if (scalar @{$self->{randomPool}} > 0)
        {
            my $code = 'no';
            my $idx = 0;
            while ($code eq 'no')
            {
               $idx = int rand(scalar @{$self->{randomPool}});
               $realId = $self->{randomPool}->[$idx]->{realId};
               $code = $self->displayInWindow($realId, 'random');
               splice @{$self->{randomPool}}, $idx, 1;
               last if ! @{$self->{randomPool}};
            }
            $message = $self->{lang}->{RandomEnd} if $code eq 'no';
            if ($code eq 'ok')
            {
                foreach my $filter(@{$self->{model}->{random}})
                {
                    next if !exists $filter->{after};
                    my $field = $filter->{field};
                    ($self->{items}->getItemsListFiltered)->[$realId]->{$field} = $filter->{after};
                    $self->{panel}->$field($filter->{after})
                        if $self->{items}->{currentItem} == $realId;
                }
                $self->markAsUpdated; # status of item may have changed
            }
        }
        else
        {
            $message = $self->{lang}->{RandomError};
        }

        if ($message)
        {
            my $dialog = Gtk3::MessageDialog->new($self,
                                                   [qw/modal destroy-with-parent/],
                                                   'info',
                                                   'ok',
                                                   $message);
            $dialog->set_position('center-on-parent');
            $dialog->run();
               $dialog->destroy;
        }

        #Clean items array.
        foreach (@{$self->{items}->getItemsListFiltered})
        {
            delete $_->{realId};
        }
    }

    sub setSensitive
    {
        my ($self, $sensitive) = @_;

        $self->{menubar}->set_sensitive($sensitive);
        $self->{toolbar}->set_sensitive($sensitive);
        $self->{pane}->set_sensitive($sensitive);
    }

    sub initProgress
    {
        my ($self, $label) = @_;

        if ($label)
        {
            $self->setStatus($label);
            $self->{restoreNeeded} = 1;
        }
        return if $self->{openingFile};
        $self->setProgress(0.0);
        $self->setSensitive(0);
    }

    sub endProgress
    {
        my $self = shift;

        $self->setProgress(1.0);
        if ($self->{restoreNeeded})
        {
            $self->{restoreNeeded} = 0;
            $self->restoreStatus;
        }
        Glib::Timeout->add(500 , sub {
            $self->setProgress(0.0);
            return 0;
        });
        $self->checkSpellChecking;
        $self->setSensitive(1);
    }

    sub setProgress
    {
        my ($self, $current) = @_;

        $self->{progress}->set_fraction($current);
        GCUtils::updateUI;
    }

    sub setItemsTotal
    {
        my ($self, $total) = @_;

        $self->{step} = GCUtils::round($total / 7);
        $self->{step} = 1 if $self->{step} < 1;
        $self->{total} = $total;
    }

    sub setProgressForItemsLoad
    {
        my ($self, $current) = @_;

        return if ! $self->{openingFile};
        return if ($current % $self->{step});
        if ($self->{total})
        {
            my $value = ($current / $self->{total}) / 2;
            $value = 0.5 if $value > 0.5;
            $self->setProgress($value);
        }
        else
        {
            $self->setProgress(0.3);
        }
    }

    sub setProgressForItemsDisplay
    {
        my ($self, $current) = @_;

        return if ($current % $self->{step});
        if ($self->{total})
        {
            my $value = ($current / (2*$self->{total}));
            $value = ($value / 2) + 0.5 if $self->{openingFile};
            $value = 0.75 if $value > 0.75;
            $self->setProgress($value);
        }
        else
        {
            $self->setProgress(0.5);
        }
    }

    sub setProgressForItemsSort
    {
        my ($self, $current) = @_;
        return if ($current % $self->{step});
        if ($self->{total})
        {
            my $value = ($current / (2*$self->{total})) + 0.5;
            $value = (($value - 0.5) / 2) + 0.75 if $self->{openingFile};
            $value = 1.0 if $value > 1;
            $self->setProgress($value);
        }
        else
        {
            $self->setProgress(0.7);
        }
    }

    sub blockListUpdates
    {
        my ($self, $value) = @_;

        $self->{items}->{block} = $value;
    }

    sub reloadList
    {
        my $self = shift;

        $self->{items}->reloadList($self, 1);
        $self->endProgress;
    }

    sub setItemsList
    {
        my ($self, $init, $doNotSavePreferences) = @_;

        my $view = $self->{options}->view;
        if ($view == 4) {
            # Respetar el tema elegido en Apariencia. Antes este bloque
            # reescribia siempre KT9V1 y anulaba los cinco temas nuevos.
            eval {
                require GCJavSkins;
                GCJavSkins::apply($self, GCJavSkins::current());
                1;
            } or warn "KT9V1 skin error: $@";
        }

        # JAVkt9 P11.7: tambien quitar agrupaciones almacenadas al reconstruir
        # la lista, incluso si el modelo ya estaba abierto. No modifica peliculas.
        $self->{model}->{preferences}->groupBy('')
            if $self->{model} && $self->{model}->{preferences};

        my $current = -1;
        if ($self->{itemsView})
        {
            $current = $self->{itemsView}->getCurrentIdx if !$init;
            $self->{listPane}->remove($self->{itemsView}) if $self->{listPane};
            $self->savePreferences if ! $doNotSavePreferences;
            $self->{itemsView}->destroy;
        }

        if ($view == 0)
        {
            $self->{itemsView} = new GCTextList($self, $self->{model}->getDisplayedItems);
        }
        elsif ($view == 1)
        {
            $self->{itemsView} = new GCImageList($self);
        }
        elsif ($view == 3 || $view == 4)
        {
            $self->{itemsView} = new GCLibraryList($self);
        }
        else
        {
            $self->{itemsView} = new GCDetailedList($self);
        }
        $self->{itemsView}->{initializing} = 1;
        $self->_gcjavSyncObsidianSidebar;

        $self->{listOptionsPanel}->setView($view == 4 ? 3 : $view);

        # RC3: la vista Biblioteca tiene controles propios en su cabecera.
        # Ocultar el panel heredado sin opciones, igual que la vista Texto.
        # Imagen y Detallada conservan sus paneles de configuracion.
        if ($view == 0 || $view == 3 || $view == 4)
        {
            $self->{listOptionsPanel}->set_no_show_all(1);
            $self->{listOptionsPanel}->hide;
        }
        else
        {
            $self->{listOptionsPanel}->set_no_show_all(0);
            $self->{listOptionsPanel}->show_all;
        }

        $self->setExpandCollapseInContext($self->{itemsView}->couldExpandAll);

        if ($self->{listPane})
        {
            $self->{listPane}->pack1($self->{itemsView},1,0);
            $self->{itemsView}->show_all;

            # RC3: ancho independiente para Biblioteca.
            if ($self->{pane})
            {
                if ($view == 3 || $view == 4)
                {
                    unless ($self->{gcjavRC3LibraryActive})
                    {
                        my $old = $self->{pane}->get_position;
                        if (!$init && $old >= 200 && $old <= 650)
                        {
                            $self->{gcjavRC3ClassicSplit} = $old;
                        }
                    }

                    $self->{gcjavRC3LibraryActive} = 1;
                    my $attempts = 0;

                    Glib::Timeout->add(100, sub {
                        return 0 if !$self->{pane};
                        return 0 if $self->{options}->view != 3 && $self->{options}->view != 4;

                        my $width = $self->{pane}->get_allocation->{width};

                        if ($width < 500)
                        {
                            $attempts++;
                            return $attempts < 30 ? 1 : 0;
                        }

                        my $wine = ($self->{options} && $self->{options}->view == 4) ? 1 : 0;
                        my $target = $wine ? ($width - 5) : int($width * 0.78);
                        $target = $width - 320
                            if !$wine && ($width - $target) < 320;

                        $self->{pane}->set_position($target)
                            if $target > 0;

                        return 0;
                    });
                }
                else
                {
                    if ($self->{gcjavRC3LibraryActive})
                    {
                        $self->{pane}->set_position(
                            $self->{gcjavRC3ClassicSplit} || 320
                        );
                    }
                    $self->{gcjavRC3LibraryActive} = 0;
                }
            }
        }
        if ($self->{items})
        {
            $self->reloadList if ! $self->{initializing};
            Glib::Timeout->add(100 ,\&showCurrent, $self);
        }

        #Change corresponding item in context menu
        $self->{ignoreContextActivation} = 1;

        if ($self->{options}->tearoffMenus)
        {
            $self->{context}->{menuDisplayType}->set_active($view + 1);
        }
        else
        {
            $self->{context}->{menuDisplayType}->set_active($view);
        }
        $self->{context}->{menuDisplayType}->get_active->set_active(1);
        $self->{ignoreContextActivation} = 0;
        #Assign context menu to items list that will be in charge of displaying it.

        if (!$init)
        {
            $self->checkToolbarOptions; # if !$doNotSavePreferences;
            $self->{items}->display($current);
            $self->{itemsView}->select($current);
        }
    }

    sub checkToolbarOptions
    {
        my $self = shift;

        $self->{toolbar}->{blocked} = 1;
        # Text list doesn't support grouping
        if ($self->{options}->view == 0)
        {
            $self->{toolbar}->setGroupField('')
        }
        else
        {
            $self->{toolbar}->setGroupField($self->{model}->{preferences}->groupBy);
        }
        $self->{toolbar}->setItemsList($self->{options}->view == 4 ? 3 : $self->{options}->view);
        $self->{toolbar}->setLayout($self->{model}->{preferences}->layout);
        $self->{toolbar}->{blocked} = 0;
    }

    sub createContextMenu
    {
        my $self = shift;

        # Context menu creation. It is displayed when right clicking on a list item.
        $self->{context} = new Gtk3::Menu;

        if ($self->{options}->tearoffMenus)
        {
            $self->{context}->append(Gtk3::TearoffMenuItem->new());
        }

        $self->{contextNewWindow} = Gtk3::MenuItem->new_with_mnemonic($self->{lang}->{MenuNewWindow});
        $self->{contextNewWindow}->signal_connect("activate" , sub {
                $self->displayInWindow(undef, 'item');
        });
        $self->{context}->append($self->{contextNewWindow});

        $self->{contextExpand}->{expand} = Gtk3::MenuItem->new_with_mnemonic($self->{lang}->{ContextExpandAll});
        $self->{contextExpand}->{expand}->signal_connect('activate', sub {
            $self->{itemsView}->expandAll;
        });
        $self->{context}->append($self->{contextExpand}->{expand});

        $self->{contextExpand}->{collapse} = Gtk3::MenuItem->new_with_mnemonic($self->{lang}->{ContextCollapseAll});
        $self->{contextExpand}->{collapse}->signal_connect('activate', sub {
            $self->{itemsView}->collapseAll;
        });
        $self->{context}->append($self->{contextExpand}->{collapse});

        $self->{context}->append(Gtk3::SeparatorMenuItem->new);

        $self->{contextDuplicateItem} = Gtk3::ImageMenuItem->new_from_stock('gtk-dnd');
        $self->{contextDuplicateItem}->set_accel_path('<main>/Edit/gtk-dnd');
        $self->{contextDuplicateItem}->signal_connect('activate' , sub {
            $self->duplicateItem;
        });
        $self->{context}->append($self->{contextDuplicateItem});

        $self->{contextSelectAllItem} = Gtk3::ImageMenuItem->new_from_stock('gtk-select-all',undef);
        $self->{contextSelectAllItem}->signal_connect("activate" , sub {
            $self->selectAll;
        });
        $self->{context}->append($self->{contextSelectAllItem});

        $self->{contextItemDelete} = Gtk3::ImageMenuItem->new_from_stock('gtk-delete',undef);
        $self->{contextItemDelete}->signal_connect("activate" , sub {
            $self->deleteCurrentItem;
        });
        $self->{context}->append($self->{contextItemDelete});

        # JAVkt9 0.8.1: separate personal actor/director favorites manager.
        # It stores data under LOCALAPPDATA, not in the movie metadata or install directory.
        $self->{contextPersonFavorites} = Gtk3::MenuItem->new_with_label('★ Favoritos de actores y directores…');
        $self->{contextPersonFavorites}->signal_connect('activate', sub {
            $self->showJavPersonFavorites;
        });
        $self->{context}->append($self->{contextPersonFavorites});

        $self->{context}->append(Gtk3::SeparatorMenuItem->new);
        $self->{context}->{menuDisplayType} = new Gtk3::Menu;
        if ($self->{options}->tearoffMenus)
        {
            $self->{context}->{menuDisplayType}->append(Gtk3::TearoffMenuItem->new());
        }
        my %views = %{$self->{lang}->{OptionsViews}};
        my $displayGroup = undef;
        foreach (0..(scalar(keys %views) - 1))
        {
            my $item = Gtk3::RadioMenuItem->new_with_mnemonic($displayGroup, $views{$_});
            $item->signal_connect('activate', sub {
                my ($widget, $self) = @_;
                return if ($self->{ignoreContextActivation});
                if ($widget->get_active)
                {
                    my $group = $widget->get_group;
                    my $i = 0;
                    $i++ while ($views{$i} ne ($widget->get_children)[0]->get_label);
                    $self->{options}->view($i);
                    $self->setItemsList(0)
                        if ! $self->{initializing};
                    $self->checkView;

                }
            }, $self);
            $self->{context}->{menuDisplayType}->append($item);
            $displayGroup = $item->get_group;
        }

        $self->{context}->{itemDisplayType} = Gtk3::MenuItem->new_with_mnemonic($self->{lang}->{OptionsView});
        $self->{context}->{itemDisplayType}->set_submenu($self->{context}->{menuDisplayType});
        $self->{context}->append($self->{context}->{itemDisplayType});

        $self->{context}->{displayItem} = Gtk3::MenuItem->new_with_mnemonic($self->{lang}->{MenuDisplayMenu});
        $self->{context}->append($self->{context}->{displayItem});

        $self->{context}->append(Gtk3::SeparatorMenuItem->new);

        # Filters selection

        my $menuDisplay = Gtk3::Menu->new();
        my $filterItem = Gtk3::MenuItem->new_with_mnemonic($self->{lang}->{MenuDisplay});

        $self->{contextViewAllItems} = Gtk3::MenuItem->new_with_mnemonic($self->{lang}->{MenuViewAllItems});
        $self->{contextViewAllItems}->signal_connect("activate" , sub {
                $self->viewAllItems;
        });
        $menuDisplay->append($self->{contextViewAllItems});

        my $searchSelectedItems = Gtk3::ImageMenuItem->new_from_stock('gtk-find',undef);
        $searchSelectedItems->signal_connect("activate" , sub {
                $self->search('displayed');
        });
        $menuDisplay->append($searchSelectedItems);

        $filterItem->set_submenu($menuDisplay);
        $self->{context}->append($filterItem);

        $self->{context}->signal_connect('show' => sub {
            $self->{menubar}->attachDisplayMenu($self->{context}->{displayItem});
        });

        $self->{context}->signal_connect('hide' => sub {
            $self->{menubar}->attachDisplayMenu();
        });

        $self->{context}->show_all;
    }

    sub setExpandCollapseInContext
    {
        my ($self, $active) = @_;

        foreach (keys %{$self->{contextExpand}})
        {
            $self->{contextExpand}->{$_}->set_sensitive($active);
        }
    }

    sub contextDisplayChange
    {
        my ($self, $widget, $menuName, $number) = @_;

        return if $widget && ! $widget->get_active;
        return if $self->{menubar}->{contextUpdating};

        $self->{menubar}->{contextUpdating} = 1;
        $self->{menubar}->{$menuName}->set_active($number);
        $self->{menubar}->{$menuName}->get_active->activate;
        $self->{menubar}->{contextUpdating} = 0;
    }

    sub showCurrent
    {
        my $self = shift;

        $self->{itemsView}->showCurrent;
        return 0;
    }

    sub viewAllItems
    {
        my ($self, $self2) = @_;

        $self = $self2 if $self2;

        $self->{menubar}->selectAll;
    }

    sub transformTitle
    {
        my ($self, $title) = @_;

        return $title if ! $self->{options}->{options}->{transform};

        return $title if $title !~ $self->{articlesRegexp};
        my $sep = ($2 eq '\'') ? '\'' : '';
        return ucfirst($3)." ($1$sep)";
    }

    sub transformValue
    {
        my ($self, $value, $field, $withMulti) = @_;

        my $type = '';
        if (! $field)
        {
            print "\nDBG transformValue with no field ".$self." ".$value;
        }
        $type = $self->{model}->{fieldsInfo}->{$field}->{type}
            if defined $self->{model}->{fieldsInfo}->{$field}->{type};
        if ($self->{model}->{commonFields}->{borrower}->{name} && $field eq $self->{model}->{commonFields}->{borrower}->{name})
        {
            $value = $self->{lang}->{PanelNobody} if (! $value) || ($value eq 'none');
        }
        else
        {
            if ($type eq 'date')
            {
                $value = GCDates::timeToStr($value, $self->{options}->dateFormat);
            }
            elsif ($type =~ /list$/o)
            {
                if ($withMulti)
                {
                    $value = GCPreProcess::multipleListToArray($value);
                }
                else
                {
                    $value = GCPreProcess::multipleList($value, $type);
                }
            }
            elsif ($type eq 'options')
            {
                $value = $self->{items}->valueToDisplayed($value, $field) || $value;
            }
            elsif ($type eq 'button')
            {
                $value =~ s/.*##// if $value;
            }
            if ($field eq $self->{model}->{commonFields}->{title})
            {
               $value = $self->transformTitle($value);
            }
        }
        return $value;
    }

    sub new
    {
        my ($proto, $options, $version, $searchJob) = @_;

        my $class = ref($proto) || $proto;
        my $self  = $class->SUPER::new('toplevel');
        bless ($self, $class);

        $options->setParent($self);
        $self->{options} = $options;
        $self->{version} = $version;
        $self->{searchJob} = $searchJob;

        $self->{logosDir} = $ENV{GCS_SHARE_DIR}.'/logos/';
        $self->{hasPictures} = (-f $self->{logosDir}.'splash.png');
        $self->{tmpImageDir} = tempdir(CLEANUP => 1);

        $self->{lang} = $GCLang::langs{$self->{options}->lang};
        # RC3: agregar la vista experimental para cualquier idioma sin
        # eliminar los valores 0 (Texto), 1 (Imagen), 2 (Detallada).
        $self->{lang}->{OptionsViews}->{3} =
            ($self->{options}->lang =~ /^(?:ES|AR)$/i)
                ? 'Moderna V1' : 'Modern V1';
        $self->{lang}->{OptionsViews}->{4} =
            ($self->{options}->lang =~ /^(?:ES|AR)$/i)
                ? 'Moderna V2' : 'Modern V2';

        if (! $ENV{GCS_PROFILING})
        {
            #GCPlugins::loadPlugins;
            GCExport::loadExporters;
            GCImport::loadImporters;
        }

        if (! $options->exists('style'))
        {
            $options->style('Default')    if ($^O !~ /win32/i);
            $options->style('GCstar') if ($^O =~ /win32/i);
        }
        GCStyle::initStyles;
        my $style = $GCStyle::styles{$options->style};

        if ((! $options->exists('itemWindowWidth'))
         || (! $options->exists('itemWindowHeight')))
        {
            $options->itemWindowWidth(600);
            $options->itemWindowHeight(500);
        }

        $self->{style} = $style;

        $self->{initializing} = 1;

        # GCJav standalone: synchronous startup while splash is disabled.
        $self->init;
        $self->loadPrevious;
        $self->initEnd;
        $self->{initializing} = 0;
        $self->setSensitive(1);

        #GTK3 warning before the migration is tested
        if (0)
        {
            Glib::Timeout->add(1000 , sub {
                my $warningDialog = new GCWarningDialog($self, "!!!  Important Warning  !!!",
                    '<b><span foreground="red"> Experimental Gtk3 version : save your collections and config files before using it!  </span></b>');
                $warningDialog->show;
                return 0;
            });
        }

        # JavKT9: legacy browser-extension setup assistant disabled.
        # WebView2 + local Bridge are used instead.

        $mainFrame = $self;
        return $self;
    }

    sub gcjavHttpLocal
    {
        my ($self, $path) = @_;
        my $reply = '';
        eval {
            require IO::Socket::INET;
            my $s = IO::Socket::INET->new(
                PeerAddr => '127.0.0.1', PeerPort => 53118,
                Proto => 'tcp', Timeout => 1
            );
            if ($s)
            {
                print $s "GET $path HTTP/1.0\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n";
                while (my $line = <$s>) { $reply .= $line; last if length($reply) > 8192; }
                close $s;
            }
        };
        return $reply;
    }

    sub gcjavBridgeOk
    {
        my $self = shift;
        return $self->gcjavHttpLocal('/ping') =~ /\bOK\b/i ? 1 : 0;
    }

    sub gcjavEnsureBridge
    {
        my $self = shift;
        return 1 if $self->gcjavBridgeOk;
        my $script = File::Spec->catfile($ENV{GCS_SHARE_DIR}, 'lib', 'gcstar', 'GCPlugins', 'GCfilms', 'GCJavLibraryBridge.pl');
        # Fallback for the standalone tree where GCS_SHARE_DIR points at share/gcstar.
        if (!-f localName($script))
        {
            $script = File::Spec->catfile($ENV{GCS_SHARE_DIR}, '..', '..', 'lib', 'gcstar', 'GCPlugins', 'GCfilms', 'GCJavLibraryBridge.pl');
        }
        eval { system(1, $^X, localName($script)) if -f localName($script); };
        for (1..12)
        {
            select(undef,undef,undef,0.25);
            return 1 if $self->gcjavBridgeOk;
        }
        return 0;
    }

    sub gcjavBridgeVersion
    {
        my $self = shift;
        my $r = $self->gcjavHttpLocal('/version');
        return $1 if $r =~ /"bridge_version"\s*:\s*"([^"]+)"/i;
        return '';
    }

    sub gcjavStopOldBridge
    {
        my $self = shift;
        return 1 if !$self->gcjavBridgeOk;
        return 1 if $self->gcjavBridgeVersion eq '1.4.0';

        # Safe only: ask a GCJav Bridge that supports /shutdown to close itself.
        # Never kill an arbitrary PID just because it owns port 53118.
        $self->gcjavHttpLocal('/shutdown');
        for (1..5)
        {
            select(undef,undef,undef,0.20);
            return 1 if !$self->gcjavBridgeOk;
        }
        return 0;
    }

    sub gcjavStartBridgeAsync
    {
        my $self = shift;
        return 1 if $self->gcjavBridgeOk;

        my @roots;
        push @roots, $ENV{GCJAV_ROOT} if $ENV{GCJAV_ROOT};
        push @roots, $ENV{GCSTAR_ROOT} if $ENV{GCSTAR_ROOT};
        eval {
            require File::Basename;
            my $d = File::Basename::dirname(File::Spec->rel2abs($0));
            push @roots, File::Spec->rel2abs(File::Spec->catdir($d, '..'));
        };
        eval {
            require File::Basename;
            my $d = File::Basename::dirname(File::Spec->rel2abs(__FILE__));
            push @roots, File::Spec->rel2abs(File::Spec->catdir($d, '..', '..'));
        };

        my ($root,$launcher)=('','');
        my %seen;
        foreach my $candidate (@roots)
        {
            next if !$candidate;
            $candidate =~ s![\\/]+$!!;
            next if $seen{lc($candidate)}++;
            my $l = File::Spec->catfile($candidate,'bin','GCJavBridgeLauncher.exe');
            if (-f localName($l))
            {
                ($root,$launcher)=($candidate,$l);
                last;
            }
        }

        my $stateDir = File::Spec->catdir($ENV{LOCALAPPDATA}||'.', ($ENV{JAVKT9_PROFILE_DIR} || 'JavKT9'));
        eval { mkpath(localName($stateDir)) if !-d localName($stateDir); };
        my $diag = File::Spec->catfile($stateDir,'JavKT9-bridge-launch.log');
        my $stderr = File::Spec->catfile($stateDir,'JavKT9-bridge-stderr.log');

        # Always create both logs from GCJav itself, even if Windows cannot start launcher.
        eval {
            open(my $ef,'>>',localName($stderr));
            print $ef "=== GCJav 0.6.31 pre-launch ===\n";
            print $ef "Root: $root\nLauncher: $launcher\n";
            print $ef "Launcher exists: ".($launcher && -f localName($launcher) ? "YES":"NO")."\n";
            close $ef;

            open(my $lf,'>>',localName($diag));
            print $lf "=== Bridge launch 0.6.10 ===\n";
            print $lf "Root: $root\nLauncher: $launcher\n";
            print $lf "Launcher exists: ".($launcher && -f localName($launcher) ? "YES":"NO")."\n";
            close $lf;
        };

        if (!$root || !$launcher)
        {
            $self->{gcjavBridgeDiagnostic} =
                "GCJav no encontro GCJavBridgeLauncher.exe.\n".
                "Root: ".($root||'(vacio)')."\n".
                "Launcher: ".($launcher||'(no encontrado)');
            return 0;
        }

        $ENV{GCJAV_ROOT} = $root;
        my $rc;
        my $err = '';
        eval {
            # Same Windows async launch style already used by GCJav for browsers/explorer.
            $rc = system(1, localName($launcher));
        };
        $err = $@ if $@;

        eval {
            open(my $lf,'>>',localName($diag));
            print $lf "system(1) return: ".(defined($rc) ? $rc : '(undef)')."\n";
            print $lf "Perl eval error: $err\n" if $err;
            close $lf;
        };

        if ($err || !defined($rc))
        {
            $self->{gcjavBridgeDiagnostic} =
                "Windows no pudo ejecutar el launcher.\n".
                "Launcher: $launcher\n".
                ($err ? "Error: $err" : "system(1) no devolvio resultado.");
            return 0;
        }

        for (1..35)
        {
            select(undef,undef,undef,0.20);
            if ($self->gcjavBridgeOk)
            {
                $self->{gcjavBridgeDiagnostic} = '';
                return 1;
            }
        }

        my $tail = '';
        eval {
            if (open(my $ef,'<',localName($stderr)))
            {
                my @lines = <$ef>;
                close $ef;
                @lines = @lines[-8..-1] if @lines > 8;
                $tail = join('',@lines);
                $tail =~ s/[\r\n]+/ /g;
                $tail =~ s/\s+/ /g;
            }
        };
        $self->{gcjavBridgeDiagnostic} =
            "El launcher fue ejecutado, pero el Bridge no respondio en 7 segundos.".
            ($tail ? "\nDiagnostico: $tail" : "\nNo hubo salida adicional.");
        return 0;
    }

    sub gcjavExtensionSeen
    {
        my $self = shift;
        my $r = $self->gcjavHttpLocal('/status');
        return $r =~ /"extension_seen"\s*:\s*true/i ? 1 : 0;
    }

    sub gcjavExtensionSource
    {
        my $self = shift;
        my $r = $self->gcjavHttpLocal('/status');
        return $1 if $r =~ /"source"\s*:\s*"([^"]*)"/i;
        return '';
    }

    sub gcjavDetectedBrowsers
    {
        my $self = shift;
        my @out;
        my @defs = (
            ['Opera', [
                File::Spec->catfile($ENV{LOCALAPPDATA}||'', 'Programs','Opera','opera.exe'),
                File::Spec->catfile($ENV{LOCALAPPDATA}||'', 'Programs','Opera GX','opera.exe')
            ]],
            ['Maxthon', [
                File::Spec->catfile($ENV{'ProgramFiles'}||'', 'Maxthon','Application','Maxthon.exe'),
                File::Spec->catfile($ENV{'ProgramFiles(x86)'}||'', 'Maxthon','Application','Maxthon.exe'),
                File::Spec->catfile($ENV{LOCALAPPDATA}||'', 'Maxthon','Application','Maxthon.exe'),
                File::Spec->catfile($ENV{LOCALAPPDATA}||'', 'Maxthon','Maxthon.exe')
            ]],
            ['Brave', [
                File::Spec->catfile($ENV{LOCALAPPDATA}||'', 'BraveSoftware','Brave-Browser','Application','brave.exe'),
                File::Spec->catfile($ENV{'ProgramFiles'}||'', 'BraveSoftware','Brave-Browser','Application','brave.exe')
            ]],
            ['Vivaldi', [
                File::Spec->catfile($ENV{LOCALAPPDATA}||'', 'Vivaldi','Application','vivaldi.exe'),
                File::Spec->catfile($ENV{'ProgramFiles'}||'', 'Vivaldi','Application','vivaldi.exe')
            ]],
            ['Chrome', [
                File::Spec->catfile($ENV{'ProgramFiles'}||'', 'Google','Chrome','Application','chrome.exe'),
                File::Spec->catfile($ENV{'ProgramFiles(x86)'}||'', 'Google','Chrome','Application','chrome.exe'),
                File::Spec->catfile($ENV{LOCALAPPDATA}||'', 'Google','Chrome','Application','chrome.exe')
            ]],
            ['Edge', [
                File::Spec->catfile($ENV{'ProgramFiles(x86)'}||'', 'Microsoft','Edge','Application','msedge.exe'),
                File::Spec->catfile($ENV{'ProgramFiles'}||'', 'Microsoft','Edge','Application','msedge.exe')
            ]]
        );
        for my $d (@defs)
        {
            my ($name,$paths)=@$d;
            for my $p (@$paths)
            {
                if ($p && -f localName($p)) { push @out, [$name,$p]; last; }
            }
        }
        return @out;
    }

    sub gcjavOpenJavLibraryExe
    {
        my ($self, $exe) = @_;
        my $url = 'https://www.javlibrary.com/';
        if ($exe && -f localName($exe))
        {
            system(1, localName($exe), $url);
            return 1;
        }
        $self->launch($url, 'url');
        return 0;
    }

    sub gcjavSetupAssistant
    {
        # JavKT9 WebView2: legacy extension assistant permanently disabled.
        return;
    }

    sub createStockItems
    {
        my $self = shift;

        my $baseStock;
        $baseStock->{translation_domain} = 'gtk30';
        $baseStock->{keyval} = 0;
        $baseStock->{modifier} = [  ];

        $baseStock->{stock_id} = 'gtk-execute';
        $baseStock->{label} = $self->{lang}->{ToolbarRandom};
        GCUtils::Stock_add($baseStock);

        $baseStock->{stock_id} = 'gtk-refresh';
        $baseStock->{label} = $self->{lang}->{ToolbarAll};
        GCUtils::Stock_add($baseStock);

        $baseStock->{stock_id} = 'gtk-convert';
        $baseStock->{label} = $self->{lang}->{MenuImport};
        GCUtils::Stock_add($baseStock);

        $baseStock->{stock_id} = 'gtk-revert-to-saved';
        $baseStock->{label} = $self->{lang}->{MenuExport};
        GCUtils::Stock_add($baseStock);

        $baseStock->{stock_id} = 'gtk-dnd';
        $baseStock->{label} = $self->{lang}->{MenuDuplicate};
        GCUtils::Stock_add($baseStock);

        my $iconFactory = Gtk3::IconFactory->new;
        $iconFactory->add('gtk-dnd', (Gtk3::IconFactory::lookup_default ('gtk-copy')));
        $iconFactory->add_default;

        $baseStock->{stock_id} = 'gtk-jump-to';
        $baseStock->{label} = $self->{lang}->{PanelSearchButton};
        GCUtils::Stock_add($baseStock);

        $baseStock->{stock_id} = 'gtk-help';
        $baseStock->{label} = $self->{lang}->{MenuHelpContent};
        GCUtils::Stock_add($baseStock);

        $baseStock->{stock_id} = 'gtk-about';
        $baseStock->{label} = $self->{lang}->{MenuAbout};
        GCUtils::Stock_add($baseStock);

        $baseStock->{stock_id} = 'gtk-zoom-in';
        $baseStock->{label} = $self->{lang}->{ResultsPreview};
        GCUtils::Stock_add($baseStock);

        my $addStock = Gtk3::Stock::lookup('gtk-add');
        # Ctrl-T
        $addStock->{keyval} = ord('T');
        $addStock->{modifier} = [ 'control-mask' ];
        GCUtils::Stock_add($addStock);

        my $selectAllStock = Gtk3::Stock::lookup('gtk-select-all');
        if (!$selectAllStock)
        {
            $baseStock->{stock_id} = 'gtk-select-all';
            $baseStock->{label} = $self->{lang}->{DisplayOptionsAll};
            $baseStock->{modifier} = [];
            GCUtils::Stock_add($baseStock);
        }
    }

    sub showJavPersonFavorites
    {
        my $self = shift;
        eval {
            require GCJavPersonFavorites;
            require GCJavPersonFavoritesDialog;
            my $favorites = GCJavPersonFavorites->new();
            # Obtain the selected record from the same filtered list used by
            # the left-hand list (not from the panel widget, which has no getAsHash).
            my $film;
            if ($self->{items} && $self->{itemsView})
            {
                my $indexes = $self->{itemsView}->getCurrentItems;
                my $records = $self->{items}->getItemsListFiltered;
                if (ref($indexes) eq 'ARRAY' && @$indexes &&
                    ref($records) eq 'ARRAY')
                {
                    my $idx = $indexes->[0];
                    $film = $records->[$idx]
                        if defined($idx) && $idx =~ /^\d+$/ && $idx < @$records;
                }
            }
            $film = undef unless ref($film) eq 'HASH';
            # No filter: GCData returns the complete local collection.
            my $all_films = $self->{items}
                ? $self->{items}->getItemsListFiltered()
                : [];
            GCJavPersonFavoritesDialog->show($self, $favorites, $film, $all_films);
            1;
        } or do {
            my $error = $@ || 'Error desconocido';
            my $warning = Gtk3::MessageDialog->new($self, [qw/modal destroy-with-parent/],
                'error', 'ok', "No se pudieron abrir los favoritos:\\n$error");
            $warning->run;
            $warning->destroy;
        };
    }

    # KT9V1: lateral real, con acciones de la aplicacion.
    # No se crea una segunda coleccion ni se modifican registros.
    sub _gcjavObsidianSwitchView
    {
        my ($self, $view) = @_;
        return if !$self->{options} || !$self->{model} || $self->{initializing};
        return if $self->{options}->view == $view;
        $self->{options}->view($view);
        $self->setItemsList(0);
        $self->checkView;
    }

    sub _gcjavObsidianSidebar
    {
        my ($self) = @_;
        return if $self->{gcjavWineSidebar};
        my $sidebar = Gtk3::VBox->new(0, 0);
        $sidebar->set_name('GCJavSidebar');
        $sidebar->set_size_request(226, -1);
        $sidebar->set_border_width(9);
        # KT9V1: logo circular oficial, grande y centrado.
        require File::Basename;

        my $iconFile = File::Spec->catfile(
            File::Basename::dirname(__FILE__),
            '..', '..', 'share', 'gcstar',
            'Logo_Circular.png'
        );

        my $iconPixbuf = eval {
            -f $iconFile
                ? Gtk3::Gdk::Pixbuf->new_from_file_at_scale(
                    $iconFile, 100, 100, 1
                )
                : undef;
        };

        warn "KT9V1 logo: $@" if $@;

        if ($iconPixbuf) {
            my $logo = Gtk3::Image->new_from_pixbuf($iconPixbuf);
            $logo->set_name('GCJavSidebarLogo');
            $logo->set_halign('center');
            $logo->set_margin_top(14);
            $logo->set_margin_bottom(18);
            $sidebar->pack_start($logo, 0, 0, 0);
        }

        my @nav = (
          ['library','▦   Moderna V2',4],
          ['libraryrc3','▦   Moderna V1',-7],
          ['classic','▦   Clásica',-8],
          ['add','+   Agregar pelicula',-6],
          ['search','⌕   Buscar',-1],
          ['favorite','♡   Favoritas',-2],
          ['text','☷   Texto',0],
          ['image','▧   Imagen',1],
          ['detailed','▤   Detallada',2],
          ['settings','⚙   Apariencia',-3],
          ['backup','▣   Copias de seguridad',-4],
          ['menu','☰   Mostrar menú',-5],
        );
        my $index = 0;
        foreach my $row (@nav)
        {
            if ($index == 3 || $index == 7)
            {
                my $sep = Gtk3::Separator->new('horizontal');
                $sep->set_name('GCJavSidebarSeparator');
                $sep->set_margin_top(10);
                $sep->set_margin_bottom(10);
                $sidebar->pack_start($sep, 0, 0, 0);
            }
            my ($id,$title,$view) = @$row;
            my $btn = Gtk3::Button->new_with_label($title);
            $btn->set_name('GCJavNavButton');
            $btn->set_halign('fill');
            $btn->signal_connect('clicked' => sub {
                if ($view >= 0) { $self->_gcjavObsidianSwitchView($view); }
                elsif ($view == -7 || $view == -8) {
                    # Una sola aplicacion; se guarda el modo y se activa al reiniciar.
                    # No cambiar la vista a mitad de la sesion: cada modo tiene su
                    # propia distribucion y paleta de colores.
                    require GCJavSkins;
                    GCJavSkins::choose($self, $view == -7 ? 'v1' : 'clasico');
                }
                elsif ($view == -1 || $view == -2) {
                    $self->_gcjavObsidianSwitchView(4);
                    my $lib = $self->{itemsView};
                    if ($lib && $self->{options}->view == 4) {
                        if ($view == -1 && $lib->{javkt9LibrarySearch}) {
                            $lib->{javkt9LibrarySearch}->grab_focus;
                        }
                        elsif ($view == -2 && $lib->{javkt9LibraryFavoritesFilter}) {
                            $lib->{javkt9LibraryFavoritesFilter}->set_active(1);
                        }
                    }
                }
                elsif ($view == -3) { $self->_gcjavAppearance; }
                elsif ($view == -4) { $self->gcjavOpenBackupFolder; }
                elsif ($view == -6) {
                    $self->newItem;
                }
                elsif ($view == -5) {
                    if ($self->{menubar}) {
                        my $mostrar = !$self->{menubar}->get_visible;
                        $self->{menubar}->set_no_show_all(0);
                        $self->setDisplayMenuBar($mostrar ? 1 : 0);
                        $self->_gcjavWineChrome;
                    }
                }
                $self->_gcjavSyncObsidianSidebar if $view != -5;
            });
            $sidebar->pack_start($btn, 0, 0, 1);
            $self->{gcjavWineNavButtons}->{$id} = $btn;
            $index++;
        }
        my $spacer = Gtk3::Label->new('');
        $sidebar->pack_start($spacer, 1, 1, 0);
        my $posterFile = File::Spec->catfile($ENV{GCS_SHARE_DIR} || '', 'obsidian-wine-sidebar.png');
        if (-f $posterFile)
        {
            eval {
                my $pixbuf = Gtk3::Gdk::Pixbuf->new_from_file_at_scale($posterFile, 205, 175, 1);
                my $image = Gtk3::Image->new_from_pixbuf($pixbuf);
                $sidebar->pack_start($image, 0, 0, 5);
                1;
            };
        }
        my $footer = Gtk3::Label->new('JavKT9  ·  Colecciones');
        $footer->set_name('GCJavSidebarFooter');
        $sidebar->pack_start($footer, 0, 0, 12);
        $self->{mainHbox}->pack_start($sidebar, 0, 0, 0);
        $self->{mainHbox}->reorder_child($sidebar, 0);
        $self->{gcjavWineSidebar} = $sidebar;
        $sidebar->show_all;
        $self->_gcjavSyncObsidianSidebar;
    }

    # La barra de menus y la toolbar no se eliminan. Se pueden volver a
    # abrir, y recuperan su aspecto habitual al salir del modo Wine.
    sub _gcjavWineChrome
    {
        my ($self) = @_;
        return if !$self->{menubar} || !$self->{toolbar} || !$self->{options};

        my $kt9 = eval {
            require GCJavSkins;
            GCJavSkins::uses_kt9v1_layout();
        } || 0;

        # En Clasica y Moderna V1 no existe la barra lateral moderna.
        # Dejar visible la barra superior para poder volver a Apariencia.
        if (!$kt9 && !$self->{gcjavClassicMenuInitialized}) {
            $self->{gcjavClassicMenuInitialized} = 1;
            $self->{options}->displayMenuBar(1);
            $self->{menubar}->set_no_show_all(0);
            $self->{menubar}->show_all;
        }

        # Mostrar menu al iniciar KT9V1 por primera vez.
        # Despues solo lo controla el usuario.
        if ($kt9 && !$self->{gcjavWineMenuInitialized}) {
            $self->{gcjavWineMenuInitialized} = 1;
            $self->{options}->displayMenuBar(1);
            $self->{menubar}->set_no_show_all(0);
            $self->{menubar}->show_all;
        }

        my $compacto = $kt9 && $self->{options}->view == 4;

        if ($compacto) {
            unless ($self->{gcjavWineChromeActive}) {
                $self->{gcjavWineToolbarWasVisible}
                    = $self->{toolbar}->get_visible;
            }
            $self->{gcjavWineChromeActive} = 1;
            $self->{toolbar}->set_no_show_all(1);
            $self->{toolbar}->hide;
        }
        elsif ($self->{gcjavWineChromeActive}) {
            $self->{gcjavWineChromeActive} = 0;
            $self->{toolbar}->set_no_show_all(0);
            $self->{toolbar}->show_all
                if $self->{gcjavWineToolbarWasVisible};
        }

        if ($self->{gcjavWineNavButtons}
            && $self->{gcjavWineNavButtons}->{menu}) {
            my $visible = $self->{menubar}->get_visible;
            $self->{gcjavWineNavButtons}->{menu}->set_label(
                $visible ? '☰   Ocultar menú' : '☰   Mostrar menú'
            );
        }
    }
    sub _gcjavSyncObsidianSidebar
    {
        my ($self) = @_;
        return if !$self->{gcjavWineSidebar};

        my $kt9 = eval {
            require GCJavSkins;
            GCJavSkins::uses_kt9v1_layout();
        } || 0;

        my $view = $self->{options} ? $self->{options}->view : 4;

        if ($kt9) {
            $self->{gcjavWineSidebar}->set_no_show_all(0);
            $self->{gcjavWineSidebar}->show_all;

            my %key = (
                0 => 'text',
                1 => 'image',
                2 => 'detailed',
                3 => 'libraryrc3',
                4 => 'library'
            );

            foreach my $id (keys %{$self->{gcjavWineNavButtons}}) {
                my $b = $self->{gcjavWineNavButtons}->{$id};
                my $c = $b->get_style_context;
                $c->remove_class('gcjav-nav-active');

                $c->add_class('gcjav-nav-active')
                    if exists $key{$view} && $key{$view} eq $id;
            }
        }
        else {
            $self->{gcjavWineSidebar}->set_no_show_all(1);
            $self->{gcjavWineSidebar}->hide;
        }

        $self->_gcjavWineChrome;
    }
    sub init
    {
        my $self = shift;
        my $splash = shift;

        # JavKT9 0.9.9: aplicar interfaz elegida ANTES de crear listas y barra.
        eval {
            require GCJavSkins;
            my $view = GCJavSkins::startup_view($self->{options}->view);
            $self->{options}->view($view) if defined $view;
            1;
        } or warn "JavKT9 0.9.9 startup interface error: $@";

        $self->{options}->save if $self->checkImagesDirectory(1);

        $self->createStockItems;
        $splash->setProgress(0.01) if $splash;

        $self->{modelsFactory} = new GCModelsCache($self);

        my $settings = Gtk3::Settings::get_default();
        $settings->set_long_property("gtk-menu-images", 1, "GCstar:init");

        if ($self->{style}->{rcFile} && -r GCUtils::localName($self->{style}->{rcFile}))
        {
            my $cssProvider = Gtk3::CssProvider->new();
            my $styleContext = $self->get_style_context();
            eval
            {
                $cssProvider->load_from_file (Glib::IO::File::new_for_path($self->{style}->{rcFile}));
                Gtk3::StyleContext::add_provider_for_screen($self->get_toplevel()->get_screen(),$cssProvider, 600);
            };
        }
        elsif ($self->{style}->{name} ne 'Default')
        {
            print "\nDBG style ".$self->{style}->{name}." not ported to Gtk3, missing file ".$self->{style}->{rcFile};
        }
        $self->{AccelMapFile} = $ENV{GCS_CONFIG_HOME}.'/AccelMap';
        $self->{ignoreString} = 'gcf_000_ignore';
        $self->{imagePrefix} = 'gcstar_';

        if ($self->{searchJob}->{command})
        {
            $self->{searchJob}->{command}->autoflush(1);
            $self->{searchJob}->{data}->autoflush(1);
        }

        $self->{options}->file('') if (! -e localName($self->{options}->file));

        # GCJav: install the colored client-side title bar before setting
        # the first visible window title.
        # Barra de titulo nativa: evita bloqueo de restauracion desde barra de tareas.
        # El lanzador Win32 aplica los colores via DWM.
        # $self->_gcjavSetupTitlebar;
        $self->_gcjavSetupModernUI;
        $self->refreshTitle;

        # JAVkt9: icono de la aplicación, no los PNG heredados de GCstar.
        # La ruta de instalación es <raiz>/share/gcstar y <raiz>/icons/JavKT9-window.png.
        my $javIcon = File::Spec->catfile($ENV{GCS_SHARE_DIR}, 'JavKT9-window.png');
        my $iconLoaded = eval {
            my $pixbuf = Gtk3::Gdk::Pixbuf->new_from_file($javIcon);
            $self->set_icon($pixbuf);
            Gtk3::Window::set_default_icon_list([$pixbuf]);
            1;
        };
        if (!$iconLoaded) {
            # Fallback seguro si falta el archivo o no hay decodificador ICO.
            my $iconPrefix = $ENV{GCS_SHARE_DIR}.'/icons/gcstar_';
            my @icons = map { Gtk3::Gdk::Pixbuf->new_from_file($iconPrefix.$_.'x'.$_.'.png') } (16,32,48,64);
            Gtk3::Window::set_default_icon_list(\@icons);
        }

        $self->signal_connect(delete_event => \&beforeDestroy, $self);
        $self->signal_connect(destroy => sub { Gtk3->main_quit; });

        $self->createContextMenu;

        $splash->setProgress(0.03) if $splash;

        $self->{items} = new GCItems($self);
        $self->{panel} = 0;

        $self->{menubar} = new GCMenuBar($self, $self->{AccelMapFile});
        $self->{menubar}->set_name('GCMenubar');


        $self->{bookmarksLoader} = new GCBookmarksLoader($self, $self->{menubar});

        $self->{toolbar} = GCToolBar->new($self);

        $self->{mainVbox} = new Gtk3::VBox(0, 0);
        $self->{mainHbox} = new Gtk3::HBox(0, 0);
        $self->{pane} = new Gtk3::HPaned;
        $self->{listPane} = new Gtk3::VPaned;

        # JAVkt9: mantener un ancho razonable en la lista al maximizar.
        # La preferencia del usuario se respeta si ya la ajusto manualmente.
        my $savedListWidth = $self->{options}->split;
        $savedListWidth = 320 if !$savedListWidth || $savedListWidth > 440;
        $self->{gcjavRC3ClassicSplit} = $savedListWidth;
        $self->{gcjavRC3LibraryActive} = 0;
        $self->{pane}->set_position($savedListWidth);
        $self->{listPane}->set_position($self->{options}->listPaneSplit);
        # resize=0: al maximizar crece el panel de detalle, NO la lista.
        $self->{pane}->pack1($self->{listPane},0,0);
        $self->{pane}->signal_connect('size-allocate' => sub {
            return if !$self->{options} || $self->{options}->view != 4;
            my $wine = ($self->{options} && $self->{options}->view == 4) ? 1 : 0;
            return if !$wine;
            my $width = $self->{pane}->get_allocation->{width};
            return if $width < 300;
            my $desired = $width - 5;
            $self->{pane}->set_position($desired)
                if abs($self->{pane}->get_position - $desired) > 3;
        });
        $self->{listOptionsPanel} = new GCListOptionsPanel($self->{options}, $self);
        $self->{listPane}->pack2($self->{listOptionsPanel},1,1);

        $self->{mainVbox}->pack_start($self->{menubar}, 0, 0, 0);
        $self->{mainHbox}->pack_start($self->{pane},1,1,0);
        $self->_gcjavObsidianSidebar;
        $self->{mainVbox}->pack_start($self->{mainHbox}, 1, 1, 0);

        $self->{status} = Gtk3::Statusbar->new;
        $self->{progress} = new Gtk3::ProgressBar;
        $self->{progress}->set_size_request(100,-1);
        $self->{status}->pack_start($self->{progress}, 0, 0, 5);
        $self->{mainVbox}->pack_start($self->{status},0,0,0);

        $self->setSensitive(0);
        $self->checkToolbarPosition;
        $self->_gcjavWineChrome;
        $self->add($self->{mainVbox});

        $splash->setProgress(0.3) if $splash;

        my $gcjavW=$self->{options}->width; my $gcjavH=$self->{options}->height;
        $gcjavW=1280 if !$gcjavW || $gcjavW<1100; $gcjavH=760 if !$gcjavH || $gcjavH<700;
        $self->set_default_size($gcjavW,$gcjavH);

        $self->drag_dest_set('all', [], ['copy', 'private','default','move','link','ask']);
        $self->signal_connect(drag_data_received => \&drop_handler, $self);

        my $target_list = Gtk3::TargetList->new();

        my $atom1 = Gtk3::Gdk::Atom::intern('text/uri-list',0);
        my $atom2 = Gtk3::Gdk::Atom::intern('text/plain',0);
        $target_list->add($atom1, 0, 0);
        $target_list->add($atom2, 0, 0);
        if ($^O =~ /win32/i)
        {
            my $atom3 = Gtk3::Gdk::Atom::intern('DROPFILES_DND',0);
            $target_list->add($atom3, 0, 0);
        }

        $self->drag_dest_set_target_list($target_list);

        sub drop_handler {
            my ($widget, $context, $widget_x, $widget_y, $data, $info, $time, $self) = @_;
            my $type = $data->get_data_type->name;
            my $arrayData = $data->get_data;
            my $dropData = "";
            pop @{$arrayData} if (@{$arrayData}[-1] eq 0);
            $dropData .= chr($_) foreach (@{$arrayData});
            $dropData =~ s/\r//g;
            my $actions = $context->get_actions;
            my $targets = $data->get_targets;

            if (($type eq 'text/uri-list')
             || ($type eq 'DROPFILES_DND'))
            {
                my @files = split /\n/, $dropData;
                @files = map {decode("UTF-8",uri_unescape($_))} @files;
                my $numbers = scalar @files;
                $numbers-- if ($files[$#files] =~ /^\W*$/);

                my ($filename, undef, $extension) = fileparse($files[0],qr{\..*});
                $extension =~ s/[^\.\w]//g;
                $extension = lc($extension);
                if (($numbers == 1)
                    && ($files[0] =~ /\.gcs.?$/)
                    && ($actions & 'move')
                    && ! ($actions & 'copy'))
                {
                    # Special case when only one .gcs file is dropped
                    (my $fileName = $files[0]) =~ s/^file:\/\/(.*)\W*$/$1/;
                    $fileName =~ s/^\/// if ($^O =~ /win32/i);
                    $fileName =~ s/[\r\n]$//m;
                    $self->openFile($fileName);
                }
                elsif (($numbers == 1)
                 && ($files[0] =~ /^https?:\/\//))
                {
                    # One url has been dropped, parse it for item data
                    $self->loadUrl($files[0]);
                }
                elsif ((grep {$_ eq $extension} @GCBasicWidgets::videoExtensions)
                         && ($self->{model}->{collection}->{name} =~ /^GC(films|TVseries|TVepisodes)/))
                {
                    # At least one video file was dropped and a movie collection is open
                    $self->handleDroppedFiles(\@files, \@GCBasicWidgets::videoExtensions, 'trailer');
                }
                elsif ((grep {$_ eq $extension} @GCBasicWidgets::ebookExtensions)
                         && ($self->{model}->{collection}->{name} eq 'GCbooks'))
                {
                    # At least one ebook file was dropped and a book collection is open
                    $self->handleDroppedFiles(\@files, \@GCBasicWidgets::ebookExtensions, 'digitalfile');
                }
                elsif ((grep {$_ eq $extension} @GCBasicWidgets::audioExtensions)
                         && ($self->{model}->{collection}->{name} eq 'GCmusics'))
                {
                    # At least one audio file was dropped and a music collection is open
                    $self->handleDroppedFiles(\@files, \@GCBasicWidgets::audioExtensions, 'playlist');
                }
                elsif ($extension eq ".urls")
                {
                    # dropping a file containing a list of URLs to web pages for collection items
                    (my $file = $files[0]) =~ s/.*C://;
                    open(my $fh, $file);
                    while (! eof($fh))
                    {
                        (my $url = readline $fh) =~ s/[\n\r].*//g;
                        $self->loadUrl($url) if ($url);
                    }
                }
                else
                {
                    my $fileName = $self->{options}->file;
                    foreach (@files)
                    {
                        if (!$self->importWithDetect($_))
                        {
                            my $dialog = Gtk3::MessageDialog->new($self,
                                                                    [qw/modal destroy-with-parent/],
                                                                    'error',
                                                                    'ok',
                                                                    $self->{lang}->{ImportDropError});

                            $dialog->set_position('center-on-parent');
                            my $response = $dialog->run;
                            $dialog->destroy;

                            $self->openFile($fileName);
                            last;
                        }
                    }
                    $self->setNbItems;
                }
            }
            elsif ((my $url = $dropData) =~ m/^https?:\/\//)
            {
                $self->loadUrl($url);
            }
        }

        $splash->setProgress(0.7) if $splash;

        $self->show_all;
        # La ventana siempre abre maximizada; GTK debe calcular el ancho final
        # de las listas después del cambio de tamaño de Windows.
        $self->maximize if $^O =~ /(?:win32|cygwin)/i;

        $self->checkDisplayed;
        $self->checkView;
        $self->checkTransform;
        if ($^O =~ /(?:win32|cygwin)/i) {
            Glib::Timeout->add(180, sub {
                eval {
                    $self->{panel}->queue_resize if $self->{panel};
                    $self->{pane}->queue_resize if $self->{pane};
                };
                return 0; # ejecutar una sola vez
            });
        }

        $self->{filterSearch} = new GCFilterSearch;

        $splash->setProgress(0.09) if $splash;

        $self->{options}->searchStop(0) if ($^O =~ /win32/i);
        GCDates::setDateFormat($self->{options}->dateFormat);  # format for date/time functions
    }

    sub handleDroppedFiles
    {
        my ($self, $files, $acceptedExtensions, $field) = @_;

        foreach (@$files)
        {
            # Split filename up into parts
            my ($filename, undef, $extension) = fileparse($_,qr{\..*});
            $extension =~ /(\.\w\w\w)/;
            $extension = lc($1);

            # Double check that the current file being handled is acceptable
            if (grep {$_ eq $extension} @$acceptedExtensions)
            {
                # Extract a clean version of the filename
                (my $file = $_) =~ s/\W*$//;
                $file =~ s/^file:\/\///;
                $file =~ s/^\/// if ($^O =~ /win32/i);

                # Add a new item
                $self->newItem;

                # Set the file field to match the dropped filename
                $self->{panel}->$field(uri_unescape($file));

                # Fetch info
                $filename = uri_unescape($filename);
                $self->searchItem($filename, undef, 0, $self->{model}->{commonFields}->{title});
            }
        }
    }

    sub setPanel
    {
        my $self = shift;

        my $panelInfo;
        if (! $self->{model}->{preferences}->exists('layout') || (! $self->{model}->{preferences}->layout))
        {
            $panelInfo = $self->{model}->getDefaultPanel;
            $self->{model}->{preferences}->layout($panelInfo->{name})
        }
        else
        {
            $panelInfo = $self->{model}->{panels}->{$self->{model}->{preferences}->layout};
        }
        if ($panelInfo->{editable} eq 'true')
        {
            $self->{panel} = new GCFormPanel($self, $self->{options}, $panelInfo);
        }
        else
        {
            $self->{panel} = new GCReadOnlyPanel($self, $self->{options}, $panelInfo);
        }
        $self->{panel}->setExpandersMode($self->{options}->expandersMode);
        $self->{panel}->show_all;
    }

    sub changePanel
    {
        # $modelChanged means there was any change in the model and not that we are just
        # changing the panel because the layout was changed in preferences
        # $modelUpdated means the model is the same, but some fields were added/removed
        my ($self, $modelChanged, $modelUpdated) = @_;

        # Save previous histories
        my %savedHistories;
        if ($self->{panel})
        {
            # If there was no change or just an update, we save the history
            if ((!$modelChanged) || $modelUpdated)
            {
                foreach(@{$self->{model}->{fieldsHistory}})
                {
                    $savedHistories{$_} = $self->{panel}->getValues($_);
                }
                $self->{items}->updateSelectedItemInfoFromPanel if !$modelUpdated;
            }
            $self->{scrollPanelItem}->remove(($self->{scrollPanelItem}->get_children)[0]);
            $self->{panel}->destroy;
            $self->{pane}->remove($self->{scrollPanelItem});
            $self->{scrollPanelItem}->destroy;
        }

        $self->setPanel;
        $self->{panel}->createContent($self->{model});

        $self->{scrollPanelItem} = new Gtk3::ScrolledWindow;
        $self->{scrollPanelItem}->set_policy ('automatic', 'automatic');
        $self->{scrollPanelItem}->set_shadow_type('none');
        $self->{scrollPanelItem}->add_with_viewport($self->{panel});
        $self->{pane}->pack2($self->{scrollPanelItem},1,1);
        $self->{scrollPanelItem}->show_all;
        $self->{items}->setPanel($self->{panel});
        $self->checkBorrowers;
        $self->checkPanelContent;

        if (%savedHistories)
        {
            # Restore histories
            foreach(@{$self->{model}->{fieldsHistory}})
            {
                $self->{panel}->{$_}->setValues($savedHistories{$_});
            }
        }

        $self->{items}->displayCurrent;
        $self->checkToolbarOptions;
    }

    sub removeToolbar
    {
        my $self = shift;

        # Remove previous if exists
        if ($self->{toolbar} && $self->{mainHbox} && $self->{mainVbox})
        {
            $self->{mainHbox}->remove($self->{toolbar})
                if ($self->{toolbar}->get_parent eq $self->{mainHbox});
            $self->{mainVbox}->remove($self->{toolbar})
                if ($self->{toolbar}->get_parent eq $self->{mainVbox});
        };
    }

    sub checkToolbarPosition
    {
        my ($self, $deactivateRemoval) = @_;

        $self->removeToolbar if !$deactivateRemoval;

        my $position = $self->{options}->toolbarPosition;

        # 0 => top
        # 1 => bottom
        # 2 => left
        # 3 => right

        if ($position > 1) # left or right
        {
            $self->{toolbar}->set_orientation('vertical');
            $self->{mainHbox}->pack_start($self->{toolbar},0,0,0);
            if ($position == 2) # left
            {
                $self->{mainHbox}->reorder_child($self->{toolbar},0);
            }
            else # right
            {
                $self->{mainHbox}->reorder_child($self->{toolbar},1);
            }
        }
        else # top or bottom
        {
            $self->{toolbar}->set_orientation('horizontal');
            $self->{mainVbox}->pack_start($self->{toolbar},0,0,0 );
            if ($position == 1) # bottom
            {
                $self->{mainVbox}->reorder_child($self->{toolbar},2);
            }
            else # top
            {
                $self->{mainVbox}->reorder_child($self->{toolbar},1);
            }
        }
        $self->{toolbar}->show_all;
        $self->{toolbar}->setShowFieldsSelection($position <= 1);
    }

    sub checkDisplayed
    {
        my $self = shift;

        $self->setDisplayMenuBar($self->{options}->displayMenuBar);
        $self->setDisplayStatusBar($self->{options}->status);
        $self->setDisplayToolBar($self->{options}->toolbar);
    }

    sub checkPlugin
    {
        my $self = shift;

        $self->{plugin} = undef;
        $self->{plugin} = $self->{model}->getPlugin($self->{model}->{preferences}->plugin);
        return if ! $self->{plugin};
    }

    sub checkBorrowers
    {
        my $self = shift;

        $self->{panel}->setBorrowers;
    }

    sub checkView
    {
        my $self = shift;

        if ($self->{options}->tearoffMenus)
        {
            $self->{context}->{menuDisplayType}->set_active($self->{options}->view + 1);
        }
        else
        {
            $self->{context}->{menuDisplayType}->set_active($self->{options}->view);
        }
        $self->{context}->{menuDisplayType}->get_active->set_active(1);
    }

    sub checkTransform
    {
        my $self = shift;

        my @array = split m/,/, $self->{options}->articles;

        my $tmpExpr = '';

        foreach (@array)
        {
            s/^\s*//;
            s/\s*$//;
            $tmpExpr .= "\Q$_\E|";
        }
        chomp $tmpExpr;
        $tmpExpr =~ s/\|$//;

        $self->{articles} = \@array;
        $self->{articlesRegexp} = qr/^($tmpExpr)(\s+|')(.*)/i;
        $self->reloadList if ! $self->{initializing};
    }

    sub checkPanelContent
    {
        my $self = shift;

        my $hasToShow = 1;
        $hasToShow = 0 if (! $self->{itemsView}->getNbItems);

        $self->{panel}->setShowOption($self->getDialog('DisplayOptions')->{show}, $hasToShow);
    }

    sub checkSpellChecking
    {
        my $self = shift;

        my $lang;
        if ($self->{items})
        {
            $lang = $self->{items}->getInformation->{lang};
            $lang =~ s/^(\w*).*$/$1/ if $lang;
        }
        $self->{panel}->setSpellChecking($self->{options}->spellCheck,$lang)
            if ($self->{panel});
    }

    sub loadPrevious
    {
        my $self = shift;
        my $splash = shift;

        $self->{items}->setOptions($self->{options});

        my $success = $self->openFile($self->{options}->file);

        if ($splash)
        {
            $splash->hide if !$success;
            $splash->setProgress(0.99) if $success;
        }

        return;
    }

    sub initEnd
    {
        my $self = shift;

        if ($self->{options}->{created})
        {
            $self->{options}->checkPreviousGCfilms($self);
        }

        if (! $self->{options}->file)
        {
            $self->{splash}->destroy
                if $self->{splash};
            $self->{splash} = 0;
            $self->newList;
        }

        $self->reloadDone(0,$self->{splash});
        $self->{items}->display($self->{items}->select(-1,1));

        if ($ENV{GCS_PROFILING} > 2)
        {
            $self->leave;
        }

        $self->{changedChecked} = Glib::Timeout->add(1000 , sub {
            if ($GCGraphicComponent::somethingChanged)
            {
                $self->markAsUpdated;
                $self->{items}->updateSelectedItemInfoFromPanel(1);
                $GCGraphicComponent::somethingChanged = 0;
            }
            return 1;
        });
    }

    sub setFullScreen
    {
        my ($self, $fullscreen) = @_;

        if ($fullscreen)
        {
            $self->fullscreen;
        }
        else
        {
            $self->unfullscreen;
        }
    }

    sub setDisplayMenuBar
    {
        my ($self, $show) = @_;

        if ($show)
        {
            $self->{menubar}->show_all;
        }
        else
        {
            $self->{menubar}->hide;
        }
        $self->{options}->displayMenuBar($show);
    }

    sub setDisplayToolBar
    {
        my ($self, $show) = @_;

        if ($show)
        {
            $self->{toolbar}->show_all;
        }
        else
        {
            $self->{toolbar}->hide;
        }
        $self->{options}->toolbar($show);
    }

    sub setDisplayStatusBar
    {
        my ($self, $show) = @_;

        if ($show)
        {
            $self->{status}->show_all;
        }
        else
        {
            $self->{status}->hide;
        }
        $self->{options}->status($show);
    }

    sub setDefaultValues
    {
        my $self = shift;

        my $window = $self->getItemWindow('defaultValues');
        my $title = $self->{lang}->{MenuDefaultValues};

        $window->setTitle($title);

        my $info = $self->{model}->getDefaultValues;
        $self->{items}->displayDataInPanel($window->{panel}, $info);
        my $code = $window->show;

        if ($code eq 'ok')
        {
            my ($changed, $info, $previous) = $self->{items}->getInfoFromPanel($window->{panel}, $info);
            $self->{model}->setDefaultValues($info);
        }

        $self->saveItemWindowSettings($window);

        $window->hide;

        return $code;
    }
}

1;
