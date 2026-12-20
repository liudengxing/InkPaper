import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/ai_insight_engine.dart';
import 'package:inkpaper/services/deepseek_api_service.dart';
import 'package:inkpaper/services/iflytek_speech_service.dart';
import 'package:inkpaper/services/periodic_review_service.dart';
import 'package:inkpaper/services/voice_model_store.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/utils/responsive_utils.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/widgets/default_prompt_panel.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

class AiSettingsScreen extends StatefulWidget {
  const AiSettingsScreen({super.key});

  @override
  State<AiSettingsScreen> createState() => _AiSettingsScreenState();
}

class _AiSettingsScreenState extends State<AiSettingsScreen> {
  final _apiUrlController = TextEditingController();
  final _apiKeyController = TextEditingController();
  final _modelController = TextEditingController();
  final _customContinuationPromptController = TextEditingController();
  final _customPeriodicReviewPromptController = TextEditingController();
  final _iflytekAppIdController = TextEditingController();
  final _iflytekApiKeyController = TextEditingController();
  final _iflytekApiSecretController = TextEditingController();
  bool _obscureApiKey = true;
  bool _obscureIflytekApiKey = true;
  bool _obscureIflytekApiSecret = true;
  bool _speechInputEnabled = false;
  bool _localSpeechEnabled = false;

  // API 服务预设：DeepSeek 官方 / 自定义（兼容 OpenAI 格式的任意服务）
  String _apiPreset = AppConfig.AI_PRESET_DEEPSEEK;
  String _deepseekModel = AppConfig.DEEPSEEK_DEFAULT_MODEL;

  String _text(String zh, String en) =>
      Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    final appProvider = Provider.of<AppProvider>(context, listen: false);
    final appConfig = appProvider.appConfig;

    // 初始化输入框
    _apiUrlController.text = appConfig.aiApiUrl ?? AppConfig.DEEPSEEK_API_URL;
    _apiKeyController.text = appConfig.aiApiKey ?? '';
    _modelController.text = appConfig.aiModel;
    _customContinuationPromptController.text =
        appConfig.customContinuationPrompt ?? '';
    _customPeriodicReviewPromptController.text =
        appConfig.customPeriodicReviewPrompt ?? '';
    _iflytekAppIdController.text = appConfig.iflytekAppId ?? '';
    _iflytekApiKeyController.text = appConfig.iflytekApiKey ?? '';
    _iflytekApiSecretController.text = appConfig.iflytekApiSecret ?? '';
    _speechInputEnabled =
        appConfig.speechRecognitionMode == AppConfig.SPEECH_MODE_IFLYTEK &&
            appConfig.iflytekSpeechEnabled;
    _localSpeechEnabled = appConfig.localSpeechEnabled;

    // API 服务预设：旧配置按地址/模型推断，新配置直接读字段
    _apiPreset = appConfig.aiApiPreset;
    _deepseekModel = AppConfig.DEEPSEEK_MODELS.contains(appConfig.aiModel)
        ? appConfig.aiModel
        : AppConfig.DEEPSEEK_DEFAULT_MODEL;
    if (_apiPreset == AppConfig.AI_PRESET_DEEPSEEK) {
      // 预设模式下地址固定为官方入口，模型用下拉选中值
      _apiUrlController.text = AppConfig.DEEPSEEK_API_URL;
      _modelController.text = _deepseekModel;
    }
  }

  @override
  void dispose() {
    _apiUrlController.dispose();
    _apiKeyController.dispose();
    _modelController.dispose();
    _customContinuationPromptController.dispose();
    _customPeriodicReviewPromptController.dispose();
    _iflytekAppIdController.dispose();
    _iflytekApiKeyController.dispose();
    _iflytekApiSecretController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final appProvider = Provider.of<AppProvider>(context);
    final appConfig = appProvider.appConfig;
    final l10n = AppLocalizationsSimple.of(context) ??
        AppLocalizationsSimple(Localizations.localeOf(context));
    final isDesktop = ResponsiveUtils.isDesktop(context);
    final saveLabel = _text('保存', 'Save');

    return SettingsScaffold(
      title: l10n.aiSettings,
      showBack: !isDesktop,
      actions: [
        IconButton(
          onPressed: _showFAQDialog,
          tooltip: l10n.help,
          icon: SettingsIcon(
            SettingsGlyph.help,
            size: 21,
            color: SettingsPalette.accent(context),
          ),
        ),
      ],
      bottomBar: Tooltip(
        message: saveLabel,
        child: SettingsPrimaryButton(
          label: saveLabel,
          glyph: SettingsGlyph.check,
          onPressed: () => _saveSettings(appProvider),
        ),
      ),
      children: [
        SettingsSection(
          title: l10n.aiFeatures,
          children: [
            SettingsSwitchRow(
              glyph: SettingsGlyph.sparkle,
              title: l10n.enableAIAssistant,
              subtitle: l10n.aiAssistantDescription,
              value: appConfig.aiEnabled,
              onChanged: (value) => appProvider.updateConfig(
                appProvider.appConfig.copyWith(aiEnabled: value),
              ),
            ),
            if (appConfig.aiEnabled)
              SettingsSwitchRow(
                glyph: SettingsGlyph.draft,
                title: l10n.aiInsightSummarySetting,
                subtitle: l10n.aiInsightSummarySettingDescription,
                value: appConfig.aiInsightSummaryEnabled,
                onChanged: (value) => appProvider.updateConfig(
                  appProvider.appConfig.copyWith(
                    aiInsightSummaryEnabled: value,
                  ),
                ),
              ),
          ],
        ),
        _buildSpeechSettings(context),
        if (appConfig.aiEnabled) ...[
          _buildApiSettings(context, l10n),
          _buildModelSettings(context, l10n),
          SettingsSection(
            children: [
              SettingsRow(
                glyph: SettingsGlyph.link,
                title: l10n.testingAPIConnection,
                onTap: _testConnection,
              ),
            ],
          ),
          _buildCustomPrompts(context, appProvider, appConfig, l10n),
        ],
      ],
    );
  }

  void _changeApiPreset(String preset) {
    setState(() {
      _apiPreset = preset;
      if (preset == AppConfig.AI_PRESET_DEEPSEEK) {
        _apiUrlController.text = AppConfig.DEEPSEEK_API_URL;
        _modelController.text = _deepseekModel;
      }
    });
  }

  /// 语音模型入口的副标题：当前选的模型名（null = 默认轻量模型）。
  String _voiceModelLabel() {
    final id =
        Provider.of<AppProvider>(context, listen: false).appConfig.voiceModelId;
    final resolvedId = id ?? VoiceModelCatalog.defaultModelId;
    final label = VoiceModelCatalog.find(resolvedId)?.label;
    if (label != null) {
      return label;
    }
    return id ?? _text('轻量模型', 'Lightweight model');
  }

  Widget _buildSpeechSettings(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsSection(
            title: _text('语音输入', 'Voice Input'),
            children: [
              SettingsSwitchRow(
                glyph: SettingsGlyph.mic,
                title: _text('本地语音输入', 'On-device voice input'),
                subtitle: _text(
                  '使用本地语音模型，离线可用，无需账号或密钥。模型需先在「语音模型」中下载。',
                  'Uses an on-device voice model. Works offline; no account or '
                      'key needed. Download the model under Voice model first.',
                ),
                value: _localSpeechEnabled,
                onChanged: (value) =>
                    setState(() => _localSpeechEnabled = value),
              ),
              SettingsSwitchRow(
                glyph: SettingsGlyph.mic,
                title: _text('讯飞语音输入', 'iFlytek voice input'),
                subtitle: _text(
                  '开启并填好讯飞密钥后，首页输入条会显示麦克风。语音发送至讯飞转写，费用由讯飞账号承担。',
                  'Enable it and enter your iFlytek keys to show the mic on Home. Audio is sent to iFlytek and billed to your iFlytek account.',
                ),
                value: _speechInputEnabled,
                onChanged: (value) =>
                    setState(() => _speechInputEnabled = value),
              ),
            ],
          ),
          if (_localSpeechEnabled)
            SettingsSection(
              children: [
                SettingsRow(
                  glyph: SettingsGlyph.mic,
                  title: _text('语音模型', 'Voice model'),
                  subtitle: _voiceModelLabel(),
                  onTap: () => context.push('/voice-model-settings'),
                ),
              ],
            ),
          if (_speechInputEnabled) ...[
            SettingsSection(
              divided: false,
              children: [
                _settingsField(
                  context,
                  glyph: SettingsGlyph.star,
                  label: 'APPID',
                  controller: _iflytekAppIdController,
                  hint: _text('讯飞控制台的 APPID', 'APPID from iFlytek console'),
                ),
                _settingsField(
                  context,
                  glyph: SettingsGlyph.key,
                  label: 'APIKey',
                  controller: _iflytekApiKeyController,
                  obscureText: _obscureIflytekApiKey,
                  toggleVisibility: () => setState(
                    () => _obscureIflytekApiKey = !_obscureIflytekApiKey,
                  ),
                ),
                _settingsField(
                  context,
                  glyph: SettingsGlyph.lock,
                  label: 'APISecret',
                  controller: _iflytekApiSecretController,
                  obscureText: _obscureIflytekApiSecret,
                  toggleVisibility: () => setState(
                    () => _obscureIflytekApiSecret = !_obscureIflytekApiSecret,
                  ),
                ),
              ],
            ),
            SettingsSection(
              children: [
                SettingsRow(
                  glyph: SettingsGlyph.link,
                  title: _text('测试讯飞连接', 'Test iFlytek'),
                  onTap: _testIflytekConnection,
                ),
                SettingsRow(
                  glyph: SettingsGlyph.help,
                  title: _text('对接教程', 'Setup Guide'),
                  onTap: _showIflytekSetupGuide,
                ),
              ],
            ),
          ],
        ],
      );

  Widget _buildApiSettings(
    BuildContext context,
    AppLocalizationsSimple l10n,
  ) {
    final presets = {
      AppConfig.AI_PRESET_DEEPSEEK:
          _text('DeepSeek（官方）', 'DeepSeek (Official)'),
      AppConfig.AI_PRESET_CUSTOM:
          _text('自定义（兼容 OpenAI 格式）', 'Custom (OpenAI-compatible)'),
    };
    final presetTitle = _text('API 服务', 'API Service');
    final isOfficial = _apiPreset == AppConfig.AI_PRESET_DEEPSEEK;
    return SettingsSection(
      title: l10n.apiConfiguration,
      divided: false,
      children: [
        SettingsRow(
          glyph: SettingsGlyph.cloud,
          title: presetTitle,
          subtitle: presets[_apiPreset],
          onTap: () async {
            final preset = await _pickSetting(presetTitle, presets, _apiPreset);
            if (mounted && preset != null && preset != _apiPreset) {
              _changeApiPreset(preset);
            }
          },
        ),
        _settingsField(
          context,
          glyph: SettingsGlyph.link,
          label: l10n.apiAddressLabel,
          controller: _apiUrlController,
          hint: AppConfig.DEEPSEEK_API_URL,
          readOnly: isOfficial,
          keyboardType: TextInputType.url,
        ),
        _settingsField(
          context,
          glyph: SettingsGlyph.key,
          label: l10n.apiKeyLabel,
          controller: _apiKeyController,
          hint: l10n.enterAPIKey,
          obscureText: _obscureApiKey,
          toggleVisibility: () =>
              setState(() => _obscureApiKey = !_obscureApiKey),
        ),
      ],
    );
  }

  Widget _buildModelSettings(
    BuildContext context,
    AppLocalizationsSimple l10n,
  ) {
    final title = l10n.modelSelection;
    final isOfficial = _apiPreset == AppConfig.AI_PRESET_DEEPSEEK;
    return SettingsSection(
      title: l10n.aiModel,
      divided: false,
      children: [
        if (isOfficial) ...[
          SettingsRow(
            glyph: SettingsGlyph.sparkle,
            title: title,
            subtitle: _deepseekModel,
            onTap: () async {
              final model = await _pickSetting(
                title,
                {for (final model in AppConfig.DEEPSEEK_MODELS) model: model},
                _deepseekModel,
                description: _deepseekModelDescription,
              );
              if (mounted && model != null) {
                setState(() {
                  _deepseekModel = model;
                  _modelController.text = model;
                });
              }
            },
          ),
        ] else ...[
          _settingsField(
            context,
            glyph: SettingsGlyph.sparkle,
            label: title,
            controller: _modelController,
            hint: 'deepseek-flash / gpt-4o / qwen-plus',
          ),
          SettingsRow(
            glyph: SettingsGlyph.grid,
            title: _text('常用模型示例', 'Model examples'),
            onTap: () => _showModelSelector(context),
          ),
        ],
      ],
    );
  }

  Widget _settingsField(
    BuildContext context, {
    required SettingsGlyph glyph,
    required String label,
    required TextEditingController controller,
    String? hint,
    bool obscureText = false,
    bool readOnly = false,
    VoidCallback? toggleVisibility,
    TextInputType? keyboardType,
    int minLines = 1,
    int maxLines = 1,
  }) {
    final colors = Theme.of(context).colorScheme;
    final accent = SettingsPalette.accent(context);
    final borderColor = colors.onSurface.withValues(alpha: 0.12);

    OutlineInputBorder outline(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: color, width: width),
        );

    final Widget? suffixIcon;
    if (toggleVisibility != null) {
      suffixIcon = IconButton(
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
        icon: SettingsIcon(
          obscureText ? SettingsGlyph.eye : SettingsGlyph.eyeOff,
          size: 18,
          color: SettingsPalette.icon(context),
        ),
        tooltip:
            obscureText ? _text('显示密钥', 'Show key') : _text('隐藏密钥', 'Hide key'),
        onPressed: toggleVisibility,
      );
    } else if (readOnly) {
      suffixIcon = Padding(
        padding: const EdgeInsets.only(right: 12),
        child: SettingsIcon(
          SettingsGlyph.lock,
          size: 16,
          color: SettingsPalette.value(context),
        ),
      );
    } else {
      suffixIcon = null;
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 7),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                letterSpacing: 0.2,
                color: SettingsPalette.subtitle(context),
              ),
            ),
          ),
          TextField(
            controller: controller,
            readOnly: readOnly,
            obscureText: obscureText,
            autocorrect: toggleVisibility == null,
            enableSuggestions: toggleVisibility == null,
            keyboardType: keyboardType,
            minLines: minLines,
            maxLines: maxLines,
            style: TextStyle(
              fontSize: 14.5,
              color: colors.onSurface,
            ),
            decoration: InputDecoration(
              isDense: true,
              // 标签已经画在输入框上方。这里保留 labelText 只为兼容
              // widget test 对 TextField.decoration.labelText 的查找；
              // 透明、零字号的浮动标签在 Outline 边框下不占高度。
              labelText: label,
              floatingLabelBehavior: FloatingLabelBehavior.always,
              labelStyle: const TextStyle(
                fontSize: 0,
                height: 0,
                letterSpacing: 0,
                color: Colors.transparent,
              ),
              hintText: hint,
              hintStyle: TextStyle(
                fontSize: 14,
                color: colors.onSurface.withValues(alpha: 0.35),
              ),
              prefixIcon: Padding(
                padding: const EdgeInsets.only(left: 12, right: 10),
                child: SettingsIcon(
                  glyph,
                  size: 18,
                  color: SettingsPalette.icon(context),
                ),
              ),
              prefixIconConstraints: const BoxConstraints(
                minWidth: 40,
                minHeight: 20,
              ),
              suffixIcon: suffixIcon,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 13,
              ),
              filled: true,
              fillColor: colors.onSurface.withValues(alpha: 0.022),
              border: outline(borderColor),
              enabledBorder: outline(borderColor),
              focusedBorder: outline(accent, 1.2),
              errorBorder: outline(colors.error),
              focusedErrorBorder: outline(colors.error, 1.2),
              errorStyle: TextStyle(fontSize: 11.5, color: colors.error),
            ),
          ),
        ],
      ),
    );
  }

  Future<String?> _pickSetting(
    String title,
    Map<String, String> options,
    String selected, {
    String Function(String)? description,
  }) {
    var draft = selected;
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(title),
          scrollable: true,
          contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final option in options.entries)
                _optionRow(
                  context,
                  title: option.value,
                  subtitle: description?.call(option.key),
                  selected: draft == option.key,
                  onTap: () => setDialogState(() => draft = option.key),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(_text('取消', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, draft),
              child: Text(_text('确认', 'Confirm')),
            ),
          ],
        ),
      ),
    );
  }

  Widget _optionRow(
    BuildContext context, {
    required String title,
    required bool selected,
    required VoidCallback onTap,
    String? subtitle,
    SettingsGlyph? glyph,
  }) {
    final colors = Theme.of(context).colorScheme;
    final accent = Theme.of(context).brightness == Brightness.dark
        ? colors.secondary
        : colors.primary;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      leading: glyph == null ? null : SettingsIcon(glyph),
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle),
      selected: selected,
      selectedColor: accent,
      selectedTileColor: accent.withValues(alpha: 0.12),
      trailing: selected
          ? SettingsIcon(SettingsGlyph.check, size: 18, color: accent)
          : null,
      onTap: onTap,
    );
  }

  /// DeepSeek 官方模型的说明文案（取自 api-docs.deepseek.com）。
  String _deepseekModelDescription(String model) {
    switch (model) {
      case 'deepseek-flash':
        return _text(
          '官方默认模型（V4.1-Flash）：响应快、价格低，支持图像输入，'
              '适合日常记录、总结与提问。',
          'Official default (V4.1-Flash): fast, cheap and supports image '
              'input. Ideal for daily notes and summaries.',
        );
      case 'deepseek-v4-pro':
        return _text(
          '推理增强（V4-Pro）：适合复杂分析、长链路推理与数学/代码任务，'
              '不支持图像输入。',
          'Reasoning-first (V4-Pro): better for complex analysis, math and '
              'coding. No image input.',
        );
    }
    return '';
  }

  // 显示常用模型示例底部对话框
  void _showModelSelector(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_text('常用模型示例', 'Model examples')),
        scrollable: true,
        contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildModelCategoryHeader(
              context,
              'DeepSeek',
            ),
            _modelExample(
              context,
              glyph: SettingsGlyph.bolt,
              title: 'DeepSeek Flash',
              subtitle: _text(
                '官方默认，快且便宜',
                'Official default, fast and cheap',
              ),
              model: AppConfig.AI_MODEL_DEEPSEEK,
              apiUrl: AppConfig.DEEPSEEK_API_URL,
            ),
            _modelExample(
              context,
              glyph: SettingsGlyph.sparkle,
              title: 'DeepSeek V4 Pro',
              subtitle: _text('推理增强', 'Reasoning-first'),
              model: AppConfig.AI_MODEL_DEEPSEEK_REASONER,
              apiUrl: AppConfig.DEEPSEEK_API_URL,
            ),

            const SizedBox(height: 16),

            _buildModelCategoryHeader(
              context,
              'OpenAI',
            ),
            _modelExample(
              context,
              glyph: SettingsGlyph.sparkle,
              title: 'o3-mini',
              subtitle: _text('推理模型示例', 'Reasoning model example'),
              model: AppConfig.AI_MODEL_O3_MINI,
              apiUrl: AppConfig.OPENAI_API_URL,
            ),
            _modelExample(
              context,
              glyph: SettingsGlyph.flask,
              title: 'o1',
              subtitle: _text('推理模型示例', 'Reasoning model example'),
              model: AppConfig.AI_MODEL_O1,
              apiUrl: AppConfig.OPENAI_API_URL,
            ),
            _modelExample(
              context,
              glyph: SettingsGlyph.bolt,
              title: 'o1-mini',
              subtitle: _text(
                '轻量推理模型示例',
                'Lightweight reasoning model example',
              ),
              model: AppConfig.AI_MODEL_O1_MINI,
              apiUrl: AppConfig.OPENAI_API_URL,
            ),
            _modelExample(
              context,
              glyph: SettingsGlyph.sparkle,
              title: 'GPT-4o',
              subtitle: _text('多模态模型示例', 'Multimodal model example'),
              model: AppConfig.AI_MODEL_GPT4O,
              apiUrl: AppConfig.OPENAI_API_URL,
            ),
            _modelExample(
              context,
              glyph: SettingsGlyph.gauge,
              title: 'GPT-4o Mini',
              subtitle: _text('轻量模型示例', 'Lightweight model example'),
              model: AppConfig.AI_MODEL_GPT4O_MINI,
              apiUrl: AppConfig.OPENAI_API_URL,
            ),

            const SizedBox(height: 16),

            _buildModelCategoryHeader(context, '通义千问'),
            _modelExample(
              context,
              glyph: SettingsGlyph.star,
              title: 'Qwen Max',
              subtitle: _text('通义千问模型示例', 'Qwen model example'),
              model: AppConfig.AI_MODEL_QWEN_MAX,
              apiUrl: AppConfig.QWEN_API_URL,
            ),
            _modelExample(
              context,
              glyph: SettingsGlyph.sparkle,
              title: 'Qwen Plus',
              subtitle: _text('通义千问模型示例', 'Qwen model example'),
              model: AppConfig.AI_MODEL_QWEN_PLUS,
              apiUrl: AppConfig.QWEN_API_URL,
            ),
            _modelExample(
              context,
              glyph: SettingsGlyph.bolt,
              title: 'Qwen Turbo',
              subtitle: _text('通义千问模型示例', 'Qwen model example'),
              model: AppConfig.AI_MODEL_QWEN_TURBO,
              apiUrl: AppConfig.QWEN_API_URL,
            ),

            const SizedBox(height: 16),

            _buildModelCategoryHeader(context, '智谱 GLM'),
            _modelExample(
              context,
              glyph: SettingsGlyph.bolt,
              title: 'GLM-4-Flash',
              subtitle: _text('GLM 模型示例', 'GLM model example'),
              model: AppConfig.AI_MODEL_GLM_4_FLASH,
              apiUrl: AppConfig.ZHIPU_API_URL,
            ),
            _modelExample(
              context,
              glyph: SettingsGlyph.sparkle,
              title: 'GLM-4-Plus',
              subtitle: _text('GLM 模型示例', 'GLM model example'),
              model: AppConfig.AI_MODEL_GLM_4_PLUS,
              apiUrl: AppConfig.ZHIPU_API_URL,
            ),
            _modelExample(
              context,
              glyph: SettingsGlyph.cloud,
              title: 'GLM-4-Air',
              subtitle: _text('GLM 模型示例', 'GLM model example'),
              model: AppConfig.AI_MODEL_GLM_4_AIR,
              apiUrl: AppConfig.ZHIPU_API_URL,
            ),

            const SizedBox(height: 16),

            // 🌙 Moonshot（Kimi）
            _buildModelCategoryHeader(context, 'Moonshot AI'),
            _modelExample(
              context,
              glyph: SettingsGlyph.book,
              title: 'Kimi (128K)',
              subtitle: _text('长上下文模型示例', 'Long-context model example'),
              model: AppConfig.AI_MODEL_MOONSHOT,
              apiUrl: AppConfig.MOONSHOT_API_URL,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(_text('取消', 'Cancel')),
          ),
        ],
      ),
    );
  }

  Widget _buildModelCategoryHeader(BuildContext context, String title) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
        child: Text(title, style: Theme.of(context).textTheme.labelLarge),
      );

  Widget _modelExample(
    BuildContext context, {
    required SettingsGlyph glyph,
    required String title,
    required String subtitle,
    required String model,
    required String apiUrl,
  }) =>
      _optionRow(
        context,
        glyph: glyph,
        title: title,
        subtitle: subtitle,
        selected: _modelController.text.trim() == model &&
            _apiUrlController.text.trim() == apiUrl,
        onTap: () {
          setState(() {
            _apiUrlController.text = apiUrl;
            _modelController.text = model;
          });
          Navigator.pop(context);
        },
      );

  // 测试API连接
  Future<void> _testConnection() async {
    // 🔧 改进：使用当前输入框的值进行测试，而不是已保存的配置
    // 这样用户可以在保存前测试新配置，符合大厂最佳实践
    final currentApiUrl = _apiUrlController.text.trim();
    // 和保存走同一套清洗：免得「测试能过、保存下来的却是带引号的串」
    final currentApiKey = AppConfig.sanitizeApiKey(_apiKeyController.text);
    final currentModel = _modelController.text.trim();

    if (currentApiUrl.isEmpty) {
      SnackBarUtils.showWarning(
        context,
        _text('请先输入 API 地址', 'Enter API URL first'),
      );
      return;
    }

    if (currentApiKey.isEmpty) {
      SnackBarUtils.showWarning(
        context,
        _text('请先输入 API 密钥', 'Enter API key first'),
      );
      return;
    }

    if (currentModel.isEmpty) {
      SnackBarUtils.showWarning(
        context,
        _text('请先输入模型名称', 'Enter model name first'),
      );
      return;
    }

    // 显示加载提示
    if (mounted) {
      SnackBarUtils.showInfo(
        context,
        _text('正在测试连接...', 'Testing connection...'),
      );
    }

    try {
      // 🎯 使用当前输入框的值创建临时配置进行测试
      final apiService = DeepSeekApiService(
        apiUrl: currentApiUrl,
        apiKey: currentApiKey,
        model: currentModel,
      );

      final (success, error) = await apiService.testConnection();

      if (mounted) {
        if (success) {
          SnackBarUtils.showSuccess(
            context,
            _text(
              'API 连接测试成功，请点击右上角保存配置',
              'API connection succeeded. Save the settings to apply.',
            ),
          );
        } else {
          // 失败原因塞进对话框：服务端会回显被拒 key 的尾巴（`****abcd`），
          // SnackBar 一行显示不全，用户没法判断是「多了引号」还是「少了
          // Bearer」。顺带把这次真正发出去的地址/模型/密钥长度摊开。
          await _showConnectionFailureDialog(
            message: error ?? _text('连接失败', 'Connection failed'),
            apiUrl: currentApiUrl,
            model: currentModel,
            apiKey: currentApiKey,
          );
        }
      }
    } on Object catch (e) {
      if (mounted) {
        SnackBarUtils.showError(
          context,
          '${_text('测试失败', 'Test failed')}: $e',
        );
      }
    }
  }

  /// 「测试连接」失败的详情弹窗。
  ///
  /// 只显示密钥长度与末尾四位：既能判断 key 是不是被截断，又不会把完整
  /// 密钥摊在屏幕上。
  Future<void> _showConnectionFailureDialog({
    required String message,
    required String apiUrl,
    required String model,
    required String apiKey,
  }) async {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final textColor =
        isDarkMode ? AppTheme.darkTextPrimaryColor : AppTheme.textPrimaryColor;
    final labelColor = isDarkMode
        ? AppTheme.darkTextSecondaryColor
        : AppTheme.textSecondaryColor;
    final maskedKey = apiKey.length > 4
        ? '****${apiKey.substring(apiKey.length - 4)}'
        : '****';

    final rows = <(String, String)>[
      (_text('请求地址', 'Endpoint'), apiUrl),
      (_text('模型', 'Model'), model),
      (
        _text('密钥', 'API key'),
        _text(
          '长度 ${apiKey.length}，末尾 $maskedKey',
          'length ${apiKey.length}, tail $maskedKey',
        ),
      ),
      (_text('服务端返回', 'Response'), message),
    ];

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: isDarkMode ? AppTheme.darkCardColor : Colors.white,
        title: Text(
          _text('连接失败', 'Connection failed'),
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w600,
            color: textColor,
          ),
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final row in rows) ...[
                Text(
                  row.$1,
                  style: TextStyle(fontSize: 12, color: labelColor),
                ),
                const SizedBox(height: 2),
                SelectableText(
                  row.$2,
                  style:
                      TextStyle(fontSize: 13, height: 1.45, color: textColor),
                ),
                const SizedBox(height: 12),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(_text('知道了', 'OK')),
          ),
        ],
      ),
    );
  }

  Future<void> _testIflytekConnection() async {
    final config = _speechConfigFromInputs(
      Provider.of<AppProvider>(
        context,
        listen: false,
      ).appConfig,
    );

    if (!IflytekSpeechService(config).isConfigured) {
      SnackBarUtils.showWarning(
        context,
        _text(
          '请先填写完整的 APPID、APIKey 和 APISecret',
          'Enter APPID, APIKey, and APISecret first',
        ),
      );
      return;
    }

    SnackBarUtils.showInfo(
      context,
      _text('正在测试讯飞连接...', 'Testing iFlytek connection...'),
    );
    final ok = await IflytekSpeechService(config).testConnection();
    if (!mounted) {
      return;
    }
    if (ok) {
      SnackBarUtils.showSuccess(
        context,
        _text('讯飞连接成功，请点击右上角保存', 'iFlytek connected. Save to apply.'),
      );
    } else {
      SnackBarUtils.showError(
        context,
        _text(
          '讯飞连接失败，请检查密钥、额度和网络',
          'iFlytek connection failed. Check keys, quota, and network.',
        ),
      );
    }
  }

  AppConfig _speechConfigFromInputs(AppConfig base) {
    final appId = _iflytekAppIdController.text.trim();
    final apiKey = _iflytekApiKeyController.text.trim();
    final apiSecret = _iflytekApiSecretController.text.trim();
    return base.copyWith(
      speechRecognitionMode: AppConfig.SPEECH_MODE_IFLYTEK,
      iflytekSpeechEnabled: _speechInputEnabled,
      localSpeechEnabled: _localSpeechEnabled,
      iflytekAppId: appId.isEmpty ? null : appId,
      iflytekApiKey: apiKey.isEmpty ? null : apiKey,
      iflytekApiSecret: apiSecret.isEmpty ? null : apiSecret,
      updateIflytekAppId: true,
      updateIflytekApiKey: true,
      updateIflytekApiSecret: true,
    );
  }

  void _showIflytekSetupGuide() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_text('讯飞语音识别对接教程', 'iFlytek Setup Guide')),
        content: SingleChildScrollView(
          child: Text(
            _text(
              '1. 打开讯飞开放平台，进入控制台\n'
                  '2. 创建应用，开通“语音听写/实时语音转写”能力\n'
                  '3. 在应用详情复制 APPID、APIKey、APISecret\n'
                  '4. 回到 InkPaper 填入上方三个字段并测试连接\n'
                  '5. 返回首页，输入条右侧会出现麦克风；编辑器里也可点麦克风补充\n\n'
                  '注意：开启后语音会发送到讯飞接口识别，调用额度和费用由你的讯飞账号承担。',
              '1. Open iFlytek Open Platform and enter the console\n'
                  '2. Create an app and enable speech dictation / real-time ASR\n'
                  '3. Copy APPID, APIKey, and APISecret from the app detail page\n'
                  '4. Enter them in InkPaper and test the connection\n'
                  '5. Back on Home, a mic appears in the composer bar; the editor mic works too\n\n'
                  'Note: when enabled, audio is sent to iFlytek for recognition. Quota and costs belong to your iFlytek account.',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(AppLocalizationsSimple.of(context)?.confirm ?? '确定'),
          ),
        ],
      ),
    );
  }

  void _showFAQDialog() {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_text('AI 配置说明', 'AI setup')),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildFAQItem(
              context,
              question: '🔑 API 密钥从哪里来？',
              answer: '请到对应 AI 服务商控制台创建 API Key。\n\n'
                  '常见兼容 OpenAI 格式的服务商包括：\n'
                  '• DeepSeek：platform.deepseek.com\n'
                  '• 智谱 GLM：open.bigmodel.cn\n'
                  '• 通义千问：dashscope.aliyun.com\n'
                  '• Moonshot：platform.moonshot.cn\n'
                  '• OpenAI：platform.openai.com\n\n'
                  '具体模型名和可用 API 地址以服务商当前文档为准。',
            ),
            _buildFAQItem(
              context,
              question: '🧩 模型名称怎么填？',
              answer:
                  '模型名称直接填写服务商文档中的 model 字段，例如 deepseek-flash、gpt-4o、qwen-plus。\n\n'
                  '“示例”按钮只负责快速填入常见模型和 API 地址，不限制你输入新模型。',
            ),
            _buildFAQItem(
              context,
              question: '❌ 连接失败？',
              answer: '1. 检查 API 地址格式（需 https://）\n'
                  '2. 确认 API 密钥完整复制无误\n'
                  '3. 确认模型名和服务商当前文档一致\n'
                  '4. 检查账户额度、网络和服务商可用状态\n\n'
                  '可以先用“测试 API 连接”验证当前输入框内容。',
            ),
            _buildFAQItem(
              context,
              question: '🔧 高级功能',
              answer: '• 模型输入框：支持任意兼容 OpenAI 格式的模型名\n'
                  '• 聚合服务：可配置兼容 OpenAI 格式的中转服务\n'
                  '• 自定义提示词：个性化 AI 输出风格\n'
                  '• API 地址可自定义（代理/自建服务）',
            ),
            _buildFAQItem(
              context,
              question: '🔒 安全说明',
              answer: 'API 密钥在本机加密保存，请求时用于向你配置的 AI 服务验证身份。\n'
                  'AI 功能仅在你主动点击时调用，不会自动运行。',
            ),
            _buildFAQItem(
              context,
              question: '配置原则',
              answer: '1. 优先按服务商官方文档填写 API 地址和模型名\n'
                  '2. 保存前先测试连接，避免保存不可用配置\n'
                  '3. 自定义模式可填写服务商提供的新模型名',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(_text('关闭', 'Close')),
          ),
        ],
      ),
    );
  }

  // 构建FAQ项目
  Widget _buildFAQItem(
    BuildContext context, {
    required String question,
    required String answer,
  }) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final textColor =
        isDarkMode ? AppTheme.darkTextPrimaryColor : AppTheme.textPrimaryColor;
    final secondaryColor = isDarkMode
        ? AppTheme.darkTextSecondaryColor
        : AppTheme.textSecondaryColor;

    return Container(
      margin: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            question,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: textColor,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            answer,
            style: TextStyle(
              fontSize: 14,
              color: secondaryColor,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCustomPrompts(
    BuildContext context,
    AppProvider appProvider,
    AppConfig appConfig,
    AppLocalizationsSimple l10n,
  ) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsSection(
            title: l10n.customPrompts,
            children: [
              SettingsSwitchRow(
                glyph: SettingsGlyph.editNote,
                title: l10n.enableCustomPrompts,
                subtitle: _text(
                  '按功能设置输出规则，留空时使用默认提示词。',
                  'Set output rules for each feature. Empty fields use the default prompts.',
                ),
                value: appConfig.useCustomPrompt,
                onChanged: (value) => appProvider.updateConfig(
                  appProvider.appConfig.copyWith(useCustomPrompt: value),
                ),
              ),
            ],
          ),
          if (appConfig.useCustomPrompt) ...[
            SettingsSection(
              divided: false,
              children: [
                _settingsField(
                  context,
                  glyph: SettingsGlyph.editNote,
                  label: l10n.continuationPrompt,
                  controller: _customContinuationPromptController,
                  hint: l10n.continuationPromptHint,
                  minLines: 3,
                  maxLines: 5,
                  keyboardType: TextInputType.multiline,
                ),
                DefaultPromptPanel(
                  prompt: AIInsightEngine.defaultContinuationPrompt,
                  replacedBy: _text(
                    '自定义提示词会替换整段默认提示词，应用会附上笔记正文。',
                    'Your prompt replaces the full default prompt. The app appends the note text.',
                  ),
                  note: _text(
                    '括号里的内容在生成时填入。',
                    'The values in parentheses are filled in when generating a response.',
                  ),
                ),
                const SizedBox(height: 16),
                _settingsField(
                  context,
                  glyph: SettingsGlyph.history,
                  label: l10n.periodicReviewPrompt,
                  controller: _customPeriodicReviewPromptController,
                  hint: l10n.periodicReviewPromptHint,
                  minLines: 3,
                  maxLines: 8,
                  keyboardType: TextInputType.multiline,
                ),
                DefaultPromptPanel(
                  prompt: PeriodicReviewService.defaultSystemPrompt(
                    ReviewPeriod.week,
                  ),
                  replacedBy: _text(
                    '自定义提示词生效后，末尾仍会追加格式要求：${PeriodicReviewService.customPromptHardRequirements}',
                    'The app appends these format requirements to your custom prompt: ${PeriodicReviewService.customPromptHardRequirements}',
                  ),
                  note: _text(
                    '这里展示的是周回顾版本，月回顾的范围是 30 天。',
                    'This is the weekly version. Monthly reviews cover 30 days.',
                  ),
                ),
              ],
            ),
          ],
        ],
      );

  // 🔧 清理和验证 API Key（防止粘贴污染：零宽字符、引号、Bearer 前缀）
  String? _cleanAndValidateApiKey(String apiKey) {
    if (apiKey.isEmpty) {
      return null;
    }

    final cleaned = AppConfig.sanitizeApiKey(apiKey);

    if (cleaned.isEmpty) {
      throw const FormatException('API Key 不能为空');
    }

    // 非 ASCII 进不了请求头，服务端只会回「密钥无效」，不如在这里说清楚
    if (cleaned.runes.any((rune) => rune > 127)) {
      throw const FormatException('API Key 包含非法字符，请重新复制粘贴');
    }

    return cleaned;
  }

  // 保存设置
  Future<void> _saveSettings(AppProvider appProvider) async {
    final apiUrl = _apiUrlController.text.trim();
    var apiKey = _apiKeyController.text.trim();
    final model = _modelController.text.trim();

    // 验证输入
    if (appProvider.appConfig.aiEnabled) {
      if (apiUrl.isEmpty) {
        SnackBarUtils.showWarning(context, '请输入API地址');
        return;
      }
      if (apiKey.isEmpty) {
        SnackBarUtils.showWarning(context, '请输入API密钥');
        return;
      }
      if (model.isEmpty) {
        SnackBarUtils.showWarning(context, '请输入模型名称');
        return;
      }

      // 🔧 清理和验证 API Key
      try {
        apiKey = _cleanAndValidateApiKey(apiKey) ?? '';
      } on Object catch (e) {
        SnackBarUtils.showError(context, e.toString());
        return;
      }
    }

    // 保存配置
    final customContinuationPrompt =
        _customContinuationPromptController.text.trim();
    final customPeriodicReviewPrompt =
        _customPeriodicReviewPromptController.text.trim();
    // 开关在切换时就已经即时写进配置了，这里原样保存。两块输入框全空时不能
    // 把开关改回关闭：各 AI 服务本来就按字段判空、留空即回退默认提示词
    // （periodic_review_service:406），所以「开着但全空」
    // 在功能上等价于关闭。旧逻辑却把它当成「没启用」写回去，用户点保存只会
    // 看到开关自己弹回去，以为保存失败。
    final useCustomPrompt = appProvider.appConfig.useCustomPrompt;
    final iflytekAppId = _iflytekAppIdController.text.trim();
    final iflytekApiKey = _iflytekApiKeyController.text.trim();
    final iflytekApiSecret = _iflytekApiSecretController.text.trim();

    if (_speechInputEnabled &&
        (iflytekAppId.isEmpty ||
            iflytekApiKey.isEmpty ||
            iflytekApiSecret.isEmpty)) {
      SnackBarUtils.showWarning(
        context,
        _text(
          '开启讯飞语音识别需要填写 APPID、APIKey 和 APISecret',
          'APPID, APIKey, and APISecret are required for iFlytek speech.',
        ),
      );
      return;
    }

    final updatedConfig = appProvider.appConfig.copyWith(
      aiApiUrl: apiUrl.isEmpty ? null : apiUrl,
      aiApiKey: apiKey.isEmpty ? null : apiKey,
      aiModel: model.isEmpty ? appProvider.appConfig.aiModel : model,
      aiApiPreset: _apiPreset,
      updateAiApiUrl: true,
      updateAiApiKey: true,
      speechRecognitionMode: AppConfig.SPEECH_MODE_IFLYTEK,
      iflytekSpeechEnabled: _speechInputEnabled,
      localSpeechEnabled: _localSpeechEnabled,
      iflytekAppId: iflytekAppId.isEmpty ? null : iflytekAppId,
      iflytekApiKey: iflytekApiKey.isEmpty ? null : iflytekApiKey,
      iflytekApiSecret: iflytekApiSecret.isEmpty ? null : iflytekApiSecret,
      updateIflytekAppId: true,
      updateIflytekApiKey: true,
      updateIflytekApiSecret: true,
      useCustomPrompt: useCustomPrompt,
      customContinuationPrompt:
          customContinuationPrompt.isEmpty ? null : customContinuationPrompt,
      customPeriodicReviewPrompt: customPeriodicReviewPrompt.isEmpty
          ? null
          : customPeriodicReviewPrompt,
      updateCustomContinuationPrompt: true,
      updateCustomPeriodicReviewPrompt: true,
    );

    await appProvider.updateConfig(updatedConfig);

    if (mounted) {
      SnackBarUtils.showSuccess(
        context,
        AppLocalizationsSimple.of(context)?.saveConfiguration ?? 'AI配置已保存',
      );
      Navigator.of(context).pop();
    }
  }
}
