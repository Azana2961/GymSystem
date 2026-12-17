import 'dart:async';
import 'package:flutter/material.dart';
import 'package:gym_system/core/constants/app_settings.dart';
import 'package:gym_system/features/members/models/member_model.dart';
import 'package:gym_system/core/theme/colors.dart';
import 'package:gym_system/features/members/providers/members_provider.dart';
import 'package:gym_system/features/members/views/widgets/member_form_dialog.dart';
import 'package:gym_system/features/dashboard/views/widgets/collect_payment_dialog.dart';

class MemberTable extends StatelessWidget {
  final MembersProvider provider;
  final Function(MemberModel) onMemberSelected;
  final MemberModel? selectedMember;

  const MemberTable({
    super.key,
    required this.provider,
    required this.onMemberSelected,
    this.selectedMember,
  });

  @override
  Widget build(BuildContext context) {
    if (provider.isLoading) {
      return const Card(
        child: Center(
          child: Padding(
            padding: EdgeInsets.all(48.0),
            child: CircularProgressIndicator(color: AppColors.primary),
          ),
        ),
      );
    }

    final members = provider.paginatedMembers;

    if (members.isEmpty) {
      return Card(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(64.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.search_off, size: 64, color: AppColors.textSecondary.withValues(alpha: 0.5)),
                const SizedBox(height: 16),
                const Text('No members found', style: TextStyle(color: AppColors.textSecondary, fontSize: 18)),
                const SizedBox(height: 8),
                const Text('Try adjusting your filters or search query.', style: TextStyle(color: AppColors.textSecondary)),
              ],
            ),
          ),
        ),
      );
    }

    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                return SingleChildScrollView(
                  scrollDirection: Axis.vertical,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minWidth: constraints.maxWidth),
                      child: Theme(
                        data: Theme.of(context).copyWith(
                          dataTableTheme: DataTableThemeData(
                            dataRowCursor: WidgetStateProperty.all(SystemMouseCursors.click),
                          ),
                        ),
                        child: DataTable(
                          showCheckboxColumn: false,
                          sortColumnIndex: _getSortColumnIndex(),
                          sortAscending: provider.sortAscending,
                          headingTextStyle: const TextStyle(
                            color: AppColors.textSecondary,
                            fontWeight: FontWeight.bold,
                          ),
                          columns: [
                            DataColumn(
                              label: const Text('ID'),
                              onSort: (columnIndex, ascending) => provider.setSortOption(MemberSortOption.id),
                            ),
                            DataColumn(
                              label: const Text('Name'),
                              onSort: (columnIndex, ascending) => provider.setSortOption(MemberSortOption.name),
                            ),
                            const DataColumn(label: Text('Plan')),
                            DataColumn(
                              label: const Text('Expiry'),
                              onSort: (columnIndex, ascending) => provider.setSortOption(MemberSortOption.expiryDate),
                            ),
                            const DataColumn(label: Text('Status')),
                            const DataColumn(label: Text('')), // Actions
                          ],
                          rows: members.map((member) {
                            final isExpired = member.expiryDate.isBefore(DateTime.now());
                            final hasUdhaar = member.dueAmount > 0 || member.isPaymentPending;
                            final isInactive = !member.isActive || hasUdhaar || isExpired;
                            final isExpiringSoon = !isInactive &&
                                member.expiryDate.isAfter(DateTime.now()) &&
                                member.expiryDate.isBefore(DateTime.now().add(const Duration(days: 7)));
                            final isSelected = selectedMember?.id == member.id;

                            final Color statusColor = member.isVisitor
                                ? const Color(0xFF00E5FF)
                                : (isExpired
                                      ? AppColors.error
                                      : (hasUdhaar
                                            ? AppColors.warning
                                            : (!member.isActive ? AppColors.error : AppColors.success)));
                            final String statusLabel = member.isVisitor
                                ? 'Visitor'
                                : (member.isDeactivated
                                      ? 'Deactivated'
                                      : (isExpired
                                            ? 'Expired'
                                            : (hasUdhaar
                                                  ? (member.dueAmount > 0
                                                        ? 'Due (Rs. ${AppSettings.formatAmount(member.dueAmount)})'
                                                        : 'Due')
                                                  : (!member.isActive ? 'Inactive' : 'Active'))));

                            return DataRow(
                              selected: isSelected,
                              onSelectChanged: (_) => onMemberSelected(member),
                              color: WidgetStateProperty.resolveWith<Color?>((Set<WidgetState> states) {
                                if (states.contains(WidgetState.hovered)) return AppColors.surface.withValues(alpha: 0.5);
                                if (isSelected) return AppColors.primary.withValues(alpha: 0.1);
                                if (isExpiringSoon) return AppColors.warning.withValues(alpha: 0.05);
                                return null;
                              }),
                              cells: [
                                DataCell(Text(member.id, style: const TextStyle(fontWeight: FontWeight.bold))),
                                DataCell(Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    CircleAvatar(
                                      radius: 12,
                                      backgroundColor: statusColor.withValues(alpha: 0.2),
                                      child: Text(
                                        member.name.isNotEmpty ? member.name[0] : '?',
                                        style: TextStyle(fontSize: 12, color: statusColor, fontWeight: FontWeight.bold),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(member.name),
                                  ],
                                )),
                                DataCell(Text(member.plan)),
                                DataCell(Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text('${member.expiryDate.year}-${member.expiryDate.month.toString().padLeft(2, '0')}-${member.expiryDate.day.toString().padLeft(2, '0')}'),
                                    if (isExpiringSoon) ...[
                                      const SizedBox(width: 8),
                                      const Icon(Icons.warning_amber_rounded, color: AppColors.warning, size: 16),
                                    ]
                                  ],
                                )),
                                DataCell(
                                  Chip(
                                    backgroundColor: statusColor.withValues(alpha: 0.18),
                                    label: Text(
                                      statusLabel,
                                      style: TextStyle(
                                        color: statusColor,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                    side: BorderSide(color: statusColor.withValues(alpha: 0.35)),
                                    padding: EdgeInsets.zero,
                                  ),
                                ),
                                DataCell(
                                  PopupMenuButton<String>(
                                    icon: const Icon(Icons.more_vert, color: AppColors.textSecondary),
                                    color: AppColors.surface,
                                    onSelected: (value) {
                                      _handleAction(context, value, member);
                                    },
                                    itemBuilder: (context) {
                                      final bool isPaidThisMonth = !member.isVisitor && !isExpired && !hasUdhaar;
                                      return [
                                        const PopupMenuItem(value: 'view', child: Text('View Details')),
                                        const PopupMenuItem(value: 'edit', child: Text('Edit')),
                                        if (!member.isVisitor)
                                          PopupMenuItem(
                                            value: 'renew',
                                            enabled: !isPaidThisMonth,
                                            child: Text(
                                              isPaidThisMonth ? 'Fee Paid (This Month)' : 'Collect Fee / Renew',
                                              style: TextStyle(
                                                color: isPaidThisMonth ? AppColors.textMuted : AppColors.textPrimary,
                                              ),
                                            ),
                                          ),
                                        PopupMenuItem(
                                          value: 'toggle_status',
                                          child: Text(member.isActive ? 'Deactivate' : 'Activate'),
                                        ),
                                        const PopupMenuItem(
                                          value: 'delete',
                                          child: Text('Delete', style: TextStyle(color: AppColors.error)),
                                        ),
                                      ];
                                    },
                                  ),
                                ),
                              ],
                            );
                          }).toList(),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const Divider(height: 1),
          _buildPagination(),
        ],
      ),
    );
  }

  int _getSortColumnIndex() {
    switch (provider.sortOption) {
      case MemberSortOption.id:
        return 0;
      case MemberSortOption.name:
        return 1;
      case MemberSortOption.expiryDate:
        return 3;
    }
  }

  Widget _buildPagination() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          const Text('Rows per page:', style: TextStyle(color: AppColors.textSecondary, fontSize: 12)),
          const SizedBox(width: 8),
          DropdownButtonHideUnderline(
            child: DropdownButton<int>(
              value: provider.rowsPerPage,
              dropdownColor: AppColors.surface,
              style: const TextStyle(color: AppColors.textPrimary, fontSize: 12),
              items: [10, 20, 50].map((e) => DropdownMenuItem(value: e, child: Text(e.toString()))).toList(),
              onChanged: (val) {
                if (val != null) provider.setRowsPerPage(val);
              },
            ),
          ),
          const SizedBox(width: 24),
          Text(
            '${provider.currentPage * provider.rowsPerPage + 1}-${((provider.currentPage + 1) * provider.rowsPerPage).clamp(0, provider.totalFilteredMembers)} of ${provider.totalFilteredMembers}',
            style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
          ),
          const SizedBox(width: 24),
          IconButton(
            icon: const Icon(Icons.chevron_left),
            onPressed: provider.currentPage > 0 ? () => provider.setPage(provider.currentPage - 1) : null,
            color: provider.currentPage > 0 ? AppColors.textPrimary : AppColors.border,
            splashRadius: 20,
          ),
          IconButton(
            icon: const Icon(Icons.chevron_right),
            onPressed: provider.currentPage < provider.totalPages - 1 ? () => provider.setPage(provider.currentPage + 1) : null,
            color: provider.currentPage < provider.totalPages - 1 ? AppColors.textPrimary : AppColors.border,
            splashRadius: 20,
          ),
        ],
      ),
    );
  }

  void _handleAction(BuildContext context, String action, MemberModel member) {
    switch (action) {
      case 'view':
        onMemberSelected(member);
        break;
      case 'edit':
        showDialog(
          context: context,
          builder: (context) => MemberFormDialog(provider: provider, memberToEdit: member),
        );
        break;
      case 'renew':
        showDialog(
          context: context,
          builder: (_) => CollectPaymentDialog(initialMember: member),
        );
        break;
      case 'toggle_status':
        provider.updateMember(member.copyWith(isActive: !member.isActive));
        break;
      case 'delete':
        _showDeleteConfirm(context, member);
        break;
    }
  }

  void _showDeleteConfirm(BuildContext parentContext, MemberModel member) {
    final messenger = ScaffoldMessenger.maybeOf(parentContext);
    showDialog(
      context: parentContext,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Delete Member'),
        content: Text('Are you sure you want to delete ${member.name}?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel', style: TextStyle(color: AppColors.textSecondary)),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(dialogContext);
              provider.deleteMember(member.id);
              if (messenger == null) return;
              messenger.clearSnackBars();
              late final ScaffoldFeatureController<SnackBar, SnackBarClosedReason> controller;
              controller = messenger.showSnackBar(
                SnackBar(
                  duration: const Duration(seconds: 4),
                  backgroundColor: const Color(0xFF161B22),
                  behavior: SnackBarBehavior.floating,
                  width: 480,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: const BorderSide(color: AppColors.border, width: 1.2),
                  ),
                  content: _UndoDeleteSnackBarContent(
                    memberName: member.name,
                    totalSeconds: 4,
                    onUndo: () {
                      provider.undoDelete();
                      try {
                        controller.close();
                      } catch (_) {}
                      messenger.clearSnackBars();
                    },
                    onDismiss: () {
                      try {
                        controller.close();
                      } catch (_) {}
                      messenger.clearSnackBars();
                    },
                  ),
                ),
              );
              Future.delayed(const Duration(milliseconds: 4100), () {
                try {
                  controller.close();
                } catch (_) {}
              });
            },
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.error),
            child: const Text('Delete', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }
}

class _UndoDeleteSnackBarContent extends StatefulWidget {
  final String memberName;
  final int totalSeconds;
  final VoidCallback onUndo;
  final VoidCallback onDismiss;

  const _UndoDeleteSnackBarContent({
    required this.memberName,
    this.totalSeconds = 4,
    required this.onUndo,
    required this.onDismiss,
  });

  @override
  State<_UndoDeleteSnackBarContent> createState() => _UndoDeleteSnackBarContentState();
}

class _UndoDeleteSnackBarContentState extends State<_UndoDeleteSnackBarContent> {
  late int _remaining;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _remaining = widget.totalSeconds;
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_remaining > 1) {
        setState(() => _remaining--);
      } else {
        t.cancel();
        widget.onDismiss();
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.delete_sweep_rounded, color: AppColors.error, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '${widget.memberName} deleted',
                style: const TextStyle(
                  color: AppColors.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: AppColors.primary.withValues(alpha: 0.5)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.timer_outlined, color: AppColors.primary, size: 12),
                  const SizedBox(width: 4),
                  Text(
                    '${_remaining}s',
                    style: const TextStyle(
                      color: AppColors.primary,
                      fontWeight: FontWeight.bold,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: widget.onUndo,
              style: TextButton.styleFrom(
                foregroundColor: AppColors.primary,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text(
                'UNDO',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
              ),
            ),
            const SizedBox(width: 4),
            InkWell(
              onTap: widget.onDismiss,
              borderRadius: BorderRadius.circular(4),
              child: const Padding(
                padding: EdgeInsets.all(4.0),
                child: Icon(Icons.close_rounded, size: 16, color: AppColors.textSecondary),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 1.0, end: 0.0),
            duration: Duration(seconds: widget.totalSeconds),
            builder: (context, value, child) {
              return LinearProgressIndicator(
                value: value,
                minHeight: 2.5,
                backgroundColor: Colors.white12,
                valueColor: const AlwaysStoppedAnimation<Color>(AppColors.primary),
              );
            },
          ),
        ),
      ],
    );
  }
}
