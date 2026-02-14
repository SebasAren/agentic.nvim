local ACPClient = require("agentic.acp.acp_client")
local FileSystem = require("agentic.utils.file_system")
local Logger = require("agentic.utils.logger")

--- Vibe-specific adapter that extends ACPClient with Vibe-specific behaviors
--- @class agentic.acp.VibeACPAdapter : agentic.acp.ACPClient
local VibeACPAdapter = setmetatable({}, { __index = ACPClient })
VibeACPAdapter.__index = VibeACPAdapter

--- @param config agentic.acp.ACPProviderConfig
--- @param on_ready fun(client: agentic.acp.ACPClient)
--- @return agentic.acp.VibeACPAdapter
function VibeACPAdapter:new(config, on_ready)
    self = ACPClient.new(ACPClient, config, on_ready)

    self = setmetatable(self, VibeACPAdapter) --[[@as agentic.acp.VibeACPAdapter]]

    return self
end

--- @protected
--- @param session_id string
--- @param update agentic.acp.ToolCallMessage
function VibeACPAdapter:__handle_tool_call(session_id, update)
    -- Vibe ACP can send rawInput as string (JSON) or table
    if not update.rawInput then
        return
    end

    -- Check if empty - handle both string and table cases
    local is_empty = false
    if type(update.rawInput) == "string" then
        -- Check for empty string or empty JSON object (with optional whitespace)
        local trimmed = update.rawInput:match("^%s*(.-)%s*$")
        is_empty = trimmed == "" or trimmed == "{}"
    else
        is_empty = vim.tbl_isempty(update.rawInput)
    end

    if is_empty then
        return
    end

    local kind = update.kind

    --- @type agentic.ui.MessageWriter.ToolCallBlock
    local message = {
        tool_call_id = update.toolCallId,
        kind = kind,
        status = update.status,
        argument = update.title,
    }

    if kind == "read" or kind == "edit" then
        -- Vibe ACP sends rawInput as a JSON string, need to parse it
        local raw_input = update.rawInput

        -- If rawInput is a string (JSON), parse it
        if type(raw_input) == "string" then
            local success, parsed = pcall(vim.json.decode, raw_input)
            if success then
                raw_input = parsed
            else
                Logger.debug("Failed to parse rawInput JSON", {
                    raw_input = raw_input,
                    error = parsed,
                })
                raw_input = {}
            end
        end

        -- Ensure raw_input is a table
        if type(raw_input) ~= "table" then
            raw_input = {}
        end

        local file_path = raw_input.path or raw_input.file_path
        if file_path and file_path ~= "" then
            -- Handle file:// URIs by extracting the path
            if file_path:match("^file://") then
                file_path = file_path:gsub("^file://", "")
            end

            -- Convert to absolute path
            file_path = FileSystem.to_absolute_path(file_path)
            message.argument = FileSystem.to_smart_path(file_path)
        else
            message.argument = update.title or ""
        end

        if kind == "edit" then
            local new_string = raw_input.new_string or ""
            local old_string = raw_input.old_string or ""

            -- Handle Vibe ACP's git-style diff format in content field
            if new_string == "" and old_string == "" and raw_input.content then
                -- Vibe ACP sends git-style diff: <<<<<<< SEARCH ... ======= ... >>>>>>>> REPLACE
                local content = raw_input.content
                local search_start, search_end, old_content, new_content =
                    content:find(
                        "<<<<<<< SEARCH\n(.-)\n=======\n(.-)\n>>>>>>> REPLACE"
                    )

                if search_start and old_content and new_content then
                    old_string = old_content
                    new_string = new_content
                end
            end

            -- Ensure we have valid diff content
            if new_string == "" and old_string == "" then
                new_string = raw_input.content or raw_input.new_string or ""
                old_string = ""
            end

            message.diff = {
                new = vim.split(new_string, "\n"),
                old = vim.split(old_string, "\n"),
                all = raw_input.replace_all or false,
            }
        end
    elseif kind == "fetch" then
        local raw_input = update.rawInput

        -- If rawInput is a string (JSON), parse it
        if type(raw_input) == "string" then
            local success, parsed = pcall(vim.json.decode, raw_input)
            if success then
                raw_input = parsed
            else
                Logger.debug("Failed to parse rawInput JSON", {
                    raw_input = raw_input,
                    error = parsed,
                })
                raw_input = {}
            end
        end

        if raw_input.query then
            message.kind = "WebSearch"
            message.argument = raw_input.query
        elseif raw_input.url then
            message.argument = raw_input.url
        else
            message.argument = "unknown fetch"
        end
    else
        local raw_input = update.rawInput

        -- If rawInput is a string (JSON), parse it
        if type(raw_input) == "string" then
            local success, parsed = pcall(vim.json.decode, raw_input)
            if success then
                raw_input = parsed
            else
                Logger.debug("Failed to parse rawInput JSON", {
                    raw_input = raw_input,
                    error = parsed,
                })
                raw_input = {}
            end
        end

        local command = raw_input.command
        if type(command) == "table" then
            command = table.concat(command, " ")
        end

        message.argument = command or update.title or ""
    end

    self:__with_subscriber(session_id, function(subscriber)
        subscriber.on_tool_call(message)
    end)
end

--- @protected
--- @param session_id string
--- @param update agentic.acp.ToolCallUpdate
function VibeACPAdapter:__handle_tool_call_update(session_id, update)
    if not update.status then
        return
    end

    --- @type agentic.ui.MessageWriter.ToolCallBase
    local message = {
        tool_call_id = update.toolCallId,
        status = update.status,
    }

    if update.content and update.content[1] then
        local content = update.content[1]

        if
            content.type == "content"
            and content.content
            and content.content.text
        then
            message.body = vim.split(content.content.text, "\n")
        else
            Logger.debug("Unknown tool call update content type", {
                content_type = content.type,
                content = content.content,
                session_id = session_id,
                tool_call_id = update.toolCallId,
            })
        end
    end

    self:__with_subscriber(session_id, function(subscriber)
        subscriber.on_tool_call_update(message)
    end)
end

return VibeACPAdapter
