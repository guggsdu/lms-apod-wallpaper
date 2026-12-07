package Plugins::ApodWallpaper::Settings;

# Copyright (c) 2026 guggsdu
# SPDX-License-Identifier: MIT

use strict;
use utf8;
use base qw(Slim::Web::Settings);

use POSIX qw(strftime);
use Time::HiRes;

use Slim::Utils::Prefs;
use Slim::Utils::Strings qw(string);
use Slim::Utils::Timers;

my $prefs = preferences('plugin.apodwallpaper');

sub name { 'PLUGIN_APODWALLPAPER' }

sub page { 'plugins/ApodWallpaper/settings/basic.html' }

sub prefs {
	return ($prefs, qw(apiUrl apiKey htmlFallback language translator ollamaUrl ollamaModel
		geminiKey geminiModel time1 time2 time3 time4 brightness infoTime));
}

# run after the current request, i.e. after SUPER::handler has saved the settings
sub _later {
	my $sub = shift;
	Slim::Utils::Timers::setTimer(undef, Time::HiRes::time() + 0.1, $sub);
}

sub handler {
	my ($class, $client, $params, $callback, @args) = @_;

	my $plugin  = 'Plugins::ApodWallpaper::Plugin';
	my %models  = %{ $plugin->devices };
	my @devices = sort { lc($a->{name}) cmp lc($b->{name}) }
		map  { +{ id => $_->id, name => $_->name, model => $models{ $_->model } } }
		grep { $models{ $_->model } } Slim::Player::Client::clients();

	if ($params->{saveSettings}) {
		# browsers do not send unchecked checkboxes
		$params->{pref_htmlFallback} ||= 0;

		# devices: set the listed ones from their checkbox, keep disconnected ones as they are
		my %shown = map { lc($_->{id}) => 1 } @devices;
		my @disabled = grep { !$shown{ lc $_ } } @{ $prefs->get('disabledPlayers') || [] };
		push @disabled, map { $_->{id} } grep { !$params->{ 'player_' . $_->{id} } } @devices;
		$prefs->set('disabledPlayers', \@disabled);

		# The page never contains the Gemini key. Empty field: keep the stored
		# key, "-": delete it, anything else: new key.
		my $key = $params->{pref_geminiKey} // '';
		$key =~ s/^\s+|\s+$//g;
		$params->{pref_geminiKey} = $key eq '' ? $prefs->get('geminiKey') : $key eq '-' ? '' : $key;
	}

	if ($params->{fetchNow}) {
		_later(sub { $plugin->can('run')->() });
		$params->{warning} = string('PLUGIN_APODWALLPAPER_FETCH_STARTED');
	}

	if ($params->{testLlm}) {
		_later(sub { $plugin->can('testLlm')->() });
		$params->{warning} = string('PLUGIN_APODWALLPAPER_TEST_STARTED');
	}

	# values for the page (SUPER::handler saves the remaining settings and
	# then renders the page)
	$_->{enabled} = $plugin->can('isEnabled')->($_->{id}) for @devices;
	$params->{devices}      = \@devices;
	$params->{languages}    = $plugin->languages;
	$params->{ollamaModels} = $plugin->models('ollama');
	$params->{geminiModels} = $plugin->models('gemini');
	$params->{llmTest}      = $plugin->llmTest;
	my $key = $params->{saveSettings} ? $params->{pref_geminiKey} : $prefs->get('geminiKey');
	$params->{geminiKeyHint} = $key ? substr($key, -4) : '';
	$params->{brightnessOptions} = [ map { $_ * 10 } 3 .. 10 ];
	$params->{infoTimeOptions}   = [ 5, 10, 20, 30, 60 ];

	my $status = $plugin->status;
	$params->{status} = $status->{time}
		? strftime('%Y-%m-%d %H:%M', localtime($status->{time})) . " – $status->{msg}" : '';
	$params->{statusError} = $status->{error};

	my $next = $plugin->can('nextRun')->();
	$params->{nextRun} = $next ? strftime('%Y-%m-%d %H:%M', localtime($next)) : '';

	if (my $cur = $plugin->current) {
		$params->{current} = $cur;
	}

	# refresh the model list for the next visit
	_later(sub { $plugin->can('refreshModels')->() });

	return $class->SUPER::handler($client, $params, $callback, @args);
}

1;
