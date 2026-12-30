'use strict';
'require dom';
'require fs';
'require poll';
'require uci';
'require view';
'require form';

return view.extend({
	load: function () {
		return uci.load('timecontrol');
	},

	render: function () {
		var css = `
			/* Log text area */
			#log_textarea pre {
				padding: 10px; /* Inner padding */
				border: 1px solid #ddd;
				border-radius: 4px;
				margin-bottom: 8px;
				font-size: small;
				line-height: 1.3; /* Line height */
				white-space: pre-wrap;
				word-wrap: break-word;
				max-height: 55vh;
				min-height: 120px;
				overflow-y: auto;
				overflow-x: auto;
				box-sizing: border-box;
			}
			/* 5s auto-refresh text */
			.cbi-section small {
				margin-left: 1rem;
				font-size: small;
				color: #666; /* Dark gray color */
			}
		`;

		var log_path = '/var/log/timecontrol.log';
		var lastLogContent = '';

		function isLoggingEnabled() {
			var sections = uci.sections('timecontrol', 'timecontrol');
			if (!sections || sections.length === 0)
				return true;
			var value = sections[0].log_enabled;
			return value === undefined || value === null || value === '' || value === '1';
		}

		var log_textarea = E('div', { 'id': 'log_textarea' },
			E('img', {
				'src': L.resource(['icons/loading.gif']),
				'alt': _('Loading...'),
				'style': 'vertical-align:middle'
			}, _('Collecting data ...'))
		);

		var clear_log_button = E('div', {}, [
			E('button', {
				'class': 'cbi-button cbi-button-remove',
				'click': function (ev) {
					ev.preventDefault();
					var button = ev.target;
					button.disabled = true;
					button.textContent = _('Clear Logs...');
					fs.exec_direct('/usr/libexec/timecontrol-call', ['clear_log'])
						.then(function (res) {
							if (res && res.code !== 0)
								throw new Error(res.stderr || ('exit code ' + res.code));
							button.textContent = _('Logs cleared successfully!');
							button.disabled = false;
							button.textContent = _('Clear Logs');
							// Immediately refresh the log display box
							var message = isLoggingEnabled() ? _('Log is clean.') : _('Logging is disabled.');
							var log = E('pre', { 'wrap': 'pre' }, [message]);
							dom.content(log_textarea, log);
							lastLogContent = message;
						})
						.catch(function () {
							button.textContent = _('Failed to clear log.');
							button.disabled = false;
							button.textContent = _('Clear Logs');
						});
				}
			}, _('Clear Logs'))
		]);

		poll.add(L.bind(function () {
			if (!isLoggingEnabled()) {
				var disabledMessage = _('Logging is disabled.');
				if (disabledMessage !== lastLogContent) {
					dom.content(log_textarea, E('pre', { 'wrap': 'pre' }, [disabledMessage]));
					lastLogContent = disabledMessage;
				}
				return Promise.resolve();
			}

			return fs.read_direct(log_path, 'text')
				.then(function (res) {
					var newContent = res.trim() || _('Log is clean.');

					if (newContent !== lastLogContent) {
						var log = E('pre', { 'wrap': 'pre' }, [newContent]);
						dom.content(log_textarea, log);
						log.scrollTop = log.scrollHeight;
						lastLogContent = newContent;
					}
				}).catch(function (err) {
					var log;
					if (err.toString().includes('NotFoundError')) {
						log = E('pre', { 'wrap': 'pre' }, [_('Log file does not exist.')]);
					} else {
						log = E('pre', { 'wrap': 'pre' }, [_('Unknown error: %s').format(err)]);
					}
					dom.content(log_textarea, log);
				});
		}));

		var m = new form.Map('timecontrol', _('Log Settings'),
			_('Configure logging options and view the time control log.'));

		var s = m.section(form.TypedSection, 'timecontrol', _('Logging Settings'));
		s.anonymous = true;
		s.addremove = false;

		var o = s.option(form.Flag, 'log_enabled', _('Enable logging'));
		o.default = '1';
		o.rmempty = false;
		o.description = _('When disabled, time control does not write to /var/log/timecontrol.log.');

		o = s.option(form.Value, 'log_max_size', _('Max log size (KB)'));
		o.default = '64';
		o.placeholder = '64';
		o.datatype = 'and(uinteger,range(1,10240))';
		o.rmempty = false;
		o.depends('log_enabled', '1');
		o.description = _('Older log entries are trimmed to keep the log file within this size.');

		var log_section = m.section(form.TypedSection);
		log_section.anonymous = true;
		log_section.render = function () {
			return E('div', { 'class': 'cbi-section' }, [
				E('style', [css]),
				E('h3', {}, _('Log')),
				clear_log_button,
				log_textarea,
				E('small', {}, _('Refresh every %s seconds.').format(L.env.pollinterval)),
				E('div', { 'class': 'cbi-section-actions cbi-section-actions-right' })
			]);
		};

		return m.render().then(function (mapEl) {
			mapEl.appendChild(E('div', { 'style': 'text-align: right;  font-style: italic;' }, [
				E('span', {}, [
					_('© github '),
					E('a', {
						'href': 'https://github.com/sirpdboy/luci-app-timecontrol',
						'target': '_blank',
						'style': 'text-decoration: none;'
					}, 'by sirpdboy')
				])
			]));
			return mapEl;
		});
	}
});
