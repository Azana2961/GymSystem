import 'package:flutter/material.dart';
import 'package:gym_system/core/constants/app_settings.dart';
import 'package:gym_system/core/theme/colors.dart';
import 'package:gym_system/features/members/providers/members_provider.dart';

class MembersFilterBar extends StatelessWidget {
  final MembersProvider provider;

  const MembersFilterBar({super.key, required this.provider});

  @override
  Widget build(BuildContext context) {
    final availablePlans = AppSettings.instance.plans;
    final currentSelected = availablePlans.any((p) => p.name == provider.selectedPlanName) ||
            provider.selectedPlanName == 'all'
        ? provider.selectedPlanName
        : 'all';

    return Row(
      children: [
        const Text('Plan:', style: TextStyle(color: AppColors.textSecondary)),
        const SizedBox(width: 8),
        _buildDropdown<String>(
          value: currentSelected,
          items: [
            const DropdownMenuItem(value: 'all', child: Text('All Plans')),
            ...availablePlans.map(
              (p) => DropdownMenuItem(
                value: p.name,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 180),
                  child: Text(
                    p.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          ],
          onChanged: (val) {
            if (val != null) provider.setSelectedPlanName(val);
          },
        ),
        const Spacer(),
        const Text('Sort by:', style: TextStyle(color: AppColors.textSecondary)),
        const SizedBox(width: 8),
        _buildDropdown<MemberSortOption>(
          value: provider.sortOption,
          items: const [
            DropdownMenuItem(value: MemberSortOption.name, child: Text('Name')),
            DropdownMenuItem(value: MemberSortOption.expiryDate, child: Text('Expiry Date')),
            DropdownMenuItem(value: MemberSortOption.id, child: Text('ID')),
          ],
          onChanged: (val) {
            if (val != null) provider.setSortOption(val);
          },
        ),
        IconButton(
          icon: Icon(
            provider.sortAscending ? Icons.arrow_upward : Icons.arrow_downward,
            size: 18,
            color: AppColors.primary,
          ),
          onPressed: () {
            provider.setSortOption(provider.sortOption); // Toggles ascending/descending
          },
        ),
      ],
    );
  }

  Widget _buildDropdown<T>({
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          dropdownColor: AppColors.surface,
          items: items,
          onChanged: onChanged,
          style: const TextStyle(color: AppColors.textPrimary),
          icon: const Icon(Icons.arrow_drop_down, color: AppColors.textSecondary),
        ),
      ),
    );
  }
}
