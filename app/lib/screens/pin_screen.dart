import 'package:material_ui/material_ui.dart';

class PinScreen extends StatefulWidget {
  const PinScreen({super.key});

  @override
  State<PinScreen> createState() => _PinScreenState();
}

class _PinScreenState extends State<PinScreen> {
  static const _samples = {
    'Có thời hạn': '012 345 678',
    'Một lần': '123 456 789',
    'Vĩnh viễn': '987 654 321',
  };
  String _type = _samples.keys.first;
  bool _visible = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text('Tạo PIN', style: theme.textTheme.headlineMedium),
        const SizedBox(height: 20),
        Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            color: const Color(0xff123740),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(Icons.key_rounded, color: Color(0xff8de6cf)),
                  SizedBox(width: 8),
                  Text('PIN mẫu', style: TextStyle(color: Colors.white)),
                ],
              ),
              const SizedBox(height: 24),
              FittedBox(
                child: Text(
                  _visible ? _samples[_type]! : '••• ••• •••',
                  style: const TextStyle(
                    fontSize: 36,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 3,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        Text('Loại PIN', style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            for (final type in _samples.keys)
              ChoiceChip(
                label: Text(type),
                selected: type == _type,
                showCheckmark: false,
                onSelected: (_) => setState(() {
                  _type = type;
                  _visible = false;
                }),
              ),
          ],
        ),
        const SizedBox(height: 20),
        FilledButton.icon(
          onPressed: () => setState(() => _visible = !_visible),
          icon: Icon(
            _visible
                ? Icons.visibility_off_outlined
                : Icons.visibility_outlined,
          ),
          label: Text(_visible ? 'Ẩn PIN mẫu' : 'Xem PIN mẫu'),
        ),
        const SizedBox(height: 12),
        const Text(
          'Mã minh họa chỉ dùng để xem trước giao diện.',
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}
