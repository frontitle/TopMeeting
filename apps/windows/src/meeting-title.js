// A display-only excerpt for unnamed recordings. Keep the stored meeting title
// for editing, document synchronization and summary request deduplication.
const meetingTitleCharacters = new Intl.Segmenter(undefined, {granularity:'grapheme'});
function sidebarTitle(meeting) {
  const name = (meeting.title || '').trim();
  if (name && name !== '新会议' && name !== '未命名会议') return name;
  for (const line of meeting.lines || []) {
    if (line.live === true) continue;
    const preview = (line.text || '').trim().replace(/\s+/gu,' ');
    if (!preview) continue;
    const parts = [];
    for (const {segment} of meetingTitleCharacters.segment(preview)) {
      if (parts.length === 42) return parts.join('') + '…';
      parts.push(segment);
    }
    return preview;
  }
  return name || '新会议';
}
