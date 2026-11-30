# frozen_string_literal: true

module Actions
  # How an action step run ends, shared by the pipeline's start and finish. A
  # step run that ended meanwhile (cancelled, skipped) keeps its state.
  module StepRunOutcome
    TERMINAL_STATES = %w[completed failed skipped cancelled].freeze

    module_function

    def terminal?(step_run) = TERMINAL_STATES.include?(step_run.state.to_s)

    def done(step_run) = { "mode" => "done", "outcome" => step_run.state.to_s }

    def fail!(step_run, category, message)
      step_run.mark_failed!(message, error_category: category) unless terminal?(step_run)
      done(step_run)
    end

    def skip!(step_run, reason)
      step_run.mark_skipped!(reason) unless terminal?(step_run)
      done(step_run)
    end

    class OutputNotSaved < StandardError; end

    def condition_verdict(config, payload)
      return unless config["target"] == "condition"

      case payload.is_a?(Hash) ? payload["result"] : nil
      when true then "then"
      when false then "else"
      else :invalid
      end
    end

    def complete!(step_run, action_call, config, payload, redact: nil, asset: nil, file: nil)
      verdict = condition_verdict(config, payload)
      if verdict == :invalid
        message = "The condition did not give true or false."
        action_call.finish!(outcome: "failed", error: message)
        return step_run.with_lock { fail!(step_run, :action_failed, message) }
      end

      action_call.finish!(outcome: "succeeded")
      step_run.with_lock do
        next done(step_run) if terminal?(step_run)

        name = config["output_name"].presence || Step::ACTION_DEFAULT_OUTPUT_NAME
        if file && (name_error = MediaAsset.image_name_error(name))
          next fail!(step_run, :action_failed, name_error)
        end

        begin
          if file
            MediaAsset.write!(step_run: step_run, name: name, file_result: file)
          elsif !asset
            OutputWriter.write!(step_run: step_run, name: name, payload: payload)
          end
        rescue OutputWriter::TooLarge => e
          next fail!(step_run, :action_output_too_large, "The tool's output is too large to keep: #{e.message}.")
        rescue StandardError => e
          report_unsaved(step_run, e, redact)
          raise OutputNotSaved
        end
        step_run.update!(step_note: yield(action_call))
        step_run.branch_verdict = verdict if verdict
        step_run.mark_completed!
        done(step_run)
      end
    rescue OutputNotSaved
      step_run.with_lock { fail!(step_run, :action_failed, "The tool ran, but its output could not be saved.") }
    end

    def report_unsaved(step_run, error, redact)
      message = redact ? redact.call(error.message) : error.message
      line = "[Actions] step_run=#{step_run.id} output not saved: #{error.class}: #{message}"
      Rails.logger.warn(line)
      Sentry.capture_message(line, level: :error) if defined?(Sentry) && Sentry.initialized?
    rescue StandardError
      Rails.logger.warn("[Actions] step_run=#{step_run.id} output not saved: #{error.class}")
    end

    def unknown_advice(label) = "This action may have run. Check #{label} before retrying."
  end
end
