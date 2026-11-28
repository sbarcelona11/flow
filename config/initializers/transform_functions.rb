# frozen_string_literal: true

# JMESPath keeps its functions in one process-wide table, which aws-sdk shares: the bounded to_string and join leave
# their behaviour unchanged until a transform sets its budget on the thread.
Rails.application.config.to_prepare { Transforms::Functions.register! }
