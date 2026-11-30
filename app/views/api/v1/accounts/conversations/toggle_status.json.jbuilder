json.meta do
end

json.payload do
  json.success @status
  json.conversation_id @conversation.display_id
  json.current_status @conversation.status
  json.bot_close_result @bot_close_result if @bot_close_result
  json.snoozed_until @conversation.snoozed_until
end
