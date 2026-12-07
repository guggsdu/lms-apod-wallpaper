package Plugins::ApodWallpaper::Settings;

use strict;
use utf8;
use base qw(Slim::Web::Settings);

use POSIX qw(strftime);

use Slim::Utils::Prefs;
use Slim::Utils::Strings qw(string);

my $prefs = preferences('plugin.apodwallpaper');

sub name { 'PLUGIN_APODWALLPAPER' }

sub page { 'plugins/ApodWallpaper/settings/basic.html' }

sub prefs {
	return ($prefs, qw(apiUrl apiKey htmlFallback llm ollamaUrl ollamaModel
		time1 time2 time3 time4 brightness infoTime));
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
		$params->{pref_llm}          ||= 0;

		# devices: set the listed ones from their checkbox, keep disconnected ones as they are
		my %shown = map { lc($_->{id}) => 1 } @devices;
		my @disabled = grep { !$shown{ lc $_ } } @{ $prefs->get('disabledPlayers') || [] };
		push @disabled, map { $_->{id} } grep { !$params->{ 'player_' . $_->{id} } } @devices;
		$prefs->set('disabledPlayers', \@disabled);
	}

	if ($params->{fetchNow}) {
		$plugin->can('run')->();
		$params->{warning} = string('PLUGIN_APODWALLPAPER_FETCH_STARTED');
	}

	if ($params->{testLlm}) {
		$plugin->can('testLlm')->();
		$params->{warning} = string('PLUGIN_APODWALLPAPER_TEST_STARTED');
	}

	# values for the page (SUPER::handler saves the remaining settings and
	# then renders the page)
	$_->{enabled} = $plugin->can('isEnabled')->($_->{id}) for @devices;
	$params->{devices}   = \@devices;
	$params->{models}    = $plugin->models;
	$params->{llmTest}   = $plugin->llmTest;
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
	$plugin->can('refreshModels')->();

	return $class->SUPER::handler($client, $params, $callback, @args);
}

1;
