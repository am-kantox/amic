%{
  configs: [
    %{
      name: "default",
      files: %{
        included: [
          "lib/",
          "src/",
          "test/",
          "web/",
          "apps/*/lib/",
          "apps/*/src/",
          "apps/*/test/",
          "apps/*/web/"
        ],
        excluded: [~r"/_build/", ~r"/deps/", ~r"/node_modules/"]
      },
      plugins: [],
      requires: [],
      strict: false,
      parse_timeout: 5000,
      color: true,
      checks: %{
        enabled: [
          #
          ## Consistency Checks
          #
          {Credo.Check.Consistency.ExceptionNames, []},
          {Credo.Check.Consistency.LineEndings, []},
          {Credo.Check.Consistency.ParameterPatternMatching, []},
          {Credo.Check.Consistency.SpaceAroundOperators, []},
          {Credo.Check.Consistency.SpaceInParentheses, []},
          {Credo.Check.Consistency.TabsOrSpaces, []},

          #
          ## Design Checks
          #
          {Credo.Check.Design.AliasUsage,
           [priority: :low, if_nested_deeper_than: 3, if_called_more_often_than: 0]},
          {Credo.Check.Design.TagFIXME, []},
          {Credo.Check.Design.TagTODO, [exit_status: 2]},

          #
          ## Readability Checks
          #
          {Credo.Check.Readability.AliasOrder, []},
          {Credo.Check.Readability.FunctionNames, []},
          {Credo.Check.Readability.LargeNumbers, []},
          {Credo.Check.Readability.MaxLineLength, [priority: :low, max_length: 120]},
          {Credo.Check.Readability.ModuleAttributeNames, []},
          {Credo.Check.Readability.ModuleDoc, [ignore_names: [~r/^Mix\.Tasks\.Amic/]]},
          {Credo.Check.Readability.ModuleNames, []},
          {Credo.Check.Readability.ParenthesesInCondition, []},
          {Credo.Check.Readability.ParenthesesOnZeroArityDefs, []},
          {Credo.Check.Readability.PipeIntoAnonymousFunctions, []},
          {Credo.Check.Readability.PredicateFunctionNames, []},
          {Credo.Check.Readability.PreferImplicitTry, []},
          {Credo.Check.Readability.RedundantBlankLines, []},
          {Credo.Check.Readability.Semicolons, []},
          {Credo.Check.Readability.SpaceAfterCommas, []},
          {Credo.Check.Readability.StringSigils, []},
          {Credo.Check.Readability.TrailingBlankLine, []},
          {Credo.Check.Readability.TrailingWhiteSpace, []},
          {Credo.Check.Readability.UnnecessaryAliasExpansion, []},
          {Credo.Check.Readability.VariableNames, []},
          {Credo.Check.Readability.WithSingleClause, []},

          #
          ## Refactoring Opportunities
          #
          {Credo.Check.Refactor.Apply, []},
          {Credo.Check.Refactor.CondStatements, []},
          {Credo.Check.Refactor.CyclomaticComplexity, [max_complexity: 20]},
          {Credo.Check.Refactor.FilterCount, []},
          {Credo.Check.Refactor.FilterFilter, []},
          {Credo.Check.Refactor.FunctionArity, [max_arity: 10]},
          {Credo.Check.Refactor.LongQuoteBlocks, []},
          {Credo.Check.Refactor.MapJoin, []},
          {Credo.Check.Refactor.MatchInCondition, []},
          {Credo.Check.Refactor.NegatedConditionsInUnless, []},
          {Credo.Check.Refactor.NegatedConditionsWithElse, []},
          {Credo.Check.Refactor.Nesting, [max_nesting: 4]},
          {Credo.Check.Refactor.RedundantWithClauseResult, []},
          {Credo.Check.Refactor.RejectReject, []},
          {Credo.Check.Refactor.UnlessWithElse, []},
          {Credo.Check.Refactor.WithClauses, []},

          #
          ## Warnings
          #
          {Credo.Check.Warning.ApplicationConfigInModuleAttribute, []},
          {Credo.Check.Warning.BoolOperationOnSameValues, []},
          {Credo.Check.Warning.Dbg, []},
          {Credo.Check.Warning.ExpensiveEmptyEnumCheck, []},
          {Credo.Check.Warning.IExPry, []},
          {Credo.Check.Warning.IoInspect, []},
          {Credo.Check.Warning.MissedMetadataKeyInLoggerConfig, []},
          {Credo.Check.Warning.OperationOnSameValues, []},
          {Credo.Check.Warning.OperationWithConstantResult, []},
          {Credo.Check.Warning.RaiseInsideRescue, []},
          {Credo.Check.Warning.SpecWithStruct, []},
          {Credo.Check.Warning.StructFieldAmount, []},
          {Credo.Check.Warning.UnsafeExec, []},
          {Credo.Check.Warning.UnusedEnumOperation, []},
          {Credo.Check.Warning.UnusedFileOperation, []},
          {Credo.Check.Warning.UnusedKeywordOperation, []},
          {Credo.Check.Warning.UnusedListOperation, []},
          {Credo.Check.Warning.UnusedPathOperation, []},
          {Credo.Check.Warning.UnusedRegexOperation, []},
          {Credo.Check.Warning.UnusedStringOperation, []},
          {Credo.Check.Warning.UnusedTupleOperation, []},
          {Credo.Check.Warning.WrongTestFileExtension, []},

          #
          ## OeditusCredo — Error Handling
          #
          {OeditusCredo.Check.Warning.MissingErrorHandling,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Warning.SilentErrorCase, [exclude_test_files: true]},
          {OeditusCredo.Check.Warning.SwallowingException,
           [exclude_test_files: true, exit_status: 0]},

          #
          ## OeditusCredo — Database & Performance
          #
          {OeditusCredo.Check.Warning.InefficientFilter, [exclude_test_files: true]},
          {OeditusCredo.Check.Warning.NPlusOneQuery, [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Warning.MissingPreload, [exclude_test_files: true, exit_status: 0]},

          #
          ## OeditusCredo — LiveView & Concurrency
          #
          {OeditusCredo.Check.Warning.UnmanagedTask, [exclude_test_files: true]},
          {OeditusCredo.Check.Warning.SyncOverAsync, [exclude_test_files: true]},
          {OeditusCredo.Check.Warning.MissingHandleAsync, [exclude_test_files: true]},
          {OeditusCredo.Check.Warning.MissingThrottle, [exclude_test_files: true]},
          {OeditusCredo.Check.Warning.InlineJavascript, [exclude_test_files: true]},

          #
          ## OeditusCredo — Readability (advisory)
          #
          {OeditusCredo.Check.Readability.UnnecessaryInterpolatingSigil,
           [exclude_test_files: true, exit_status: 0]},

          #
          ## OeditusCredo — Code Quality
          #
          {OeditusCredo.Check.Warning.DirectStructUpdate,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Warning.CallbackHell,
           [max_nesting: 2, exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Warning.BlockingInPlug, [exclude_test_files: true]},

          #
          ## OeditusCredo — Code Organization & Idiomatic Refactoring (advisory)
          #
          {OeditusCredo.Check.Refactoring.PreferCasePatternMatching,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Refactoring.PreferMultiHeadFunction,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Refactoring.PreferMultiHeadForNil,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Refactoring.PreferPipelineOperator,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Refactoring.PreferInplaceMapMatching,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Refactoring.PreferInplaceListMatching,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Refactoring.PreferInplaceBinaryMatching,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Refactoring.PreferDestructuring,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Refactoring.PreferDotAccessForStructs,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Refactoring.PreferWithClause,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Refactoring.PreferTaggedTuplesForErrors,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Refactoring.PreferForComprehensionOverFilterMap,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Refactoring.PreferListPrepend,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Refactoring.PreferPatternMatchingForEmptiness,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Refactoring.PreferStringBoundariesOverRegex,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Refactoring.PreferFunctionCapture,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Refactoring.PreferShortFieldAccessCapture,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Refactoring.PreferMapMerge,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Refactoring.AvoidSinglePipe,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Refactoring.AvoidUnawaitedTaskAsync, [exclude_test_files: true]},

          #
          ## OeditusCredo — Refactoring Suggestions
          #
          {OeditusCredo.Check.Refactoring.SuggestFSM, [exclude_test_files: true, exit_status: 0]},

          #
          ## OeditusCredo — Telemetry & Observability
          #
          {OeditusCredo.Check.Warning.TelemetryInRecursiveFunction, [exclude_test_files: true]},
          {OeditusCredo.Check.Warning.MissingTelemetryInAuthPlug,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Warning.MissingTelemetryForExternalHttp,
           [exclude_test_files: true]},

          #
          ## OeditusCredo — Security
          #
          {OeditusCredo.Check.Security.SQLInjection, [exclude_test_files: true]},
          {OeditusCredo.Check.Security.OSCommandInjection, [exclude_test_files: true]},
          {OeditusCredo.Check.Security.CodeInjection, [exclude_test_files: true]},
          {OeditusCredo.Check.Security.XSSVulnerability, [exclude_test_files: true]},
          {OeditusCredo.Check.Security.MissingAuthentication, [exclude_test_files: true]},
          # Scoped to the HTTP layer; Ecto store contexts enforce auth in AmicApi.Plugs.Authorize
          {OeditusCredo.Check.Security.MissingAuthorization,
           [files: %{included: ["apps/amic_api/lib/"]}, exclude_test_files: true]},
          {OeditusCredo.Check.Security.IncorrectAuthorization, [exclude_test_files: true]},
          {OeditusCredo.Check.Security.InsecureDirectObjectReference,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Security.SensitiveDataExposure, [exclude_test_files: true]},
          {OeditusCredo.Check.Security.HardcodedCredentials, [exclude_test_files: true]},
          {OeditusCredo.Check.Security.UnsafeDeserialization, [exclude_test_files: true]},
          {OeditusCredo.Check.Security.ImproperInputValidation, [exclude_test_files: true]},
          {OeditusCredo.Check.Security.PathTraversal, [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Security.UnrestrictedFileUpload, [exclude_test_files: true]},
          # Amic is a federated ActivityPub crawler; outbound HTTP calls are guarded by Client.safe_url?/1
          {OeditusCredo.Check.Security.SSRFVulnerability,
           [exclude_test_files: true, exit_status: 0]},
          {OeditusCredo.Check.Security.TOCTOU, [exclude_test_files: true]}
        ],
        disabled: [
          # Phoenix-router heuristic: fires on Ecto schema/functions named `post` in this Plug app.
          # CSRF protection is handled by AmicApi.Plugs.Session.
          {OeditusCredo.Check.Security.MissingCSRFProtection, []},
          # Opt-in: needs persisted coverage data (`mix test --cover --export-coverage default`)
          {OeditusCredo.Check.Refactoring.ChangeRiskAntiPatterns, []},
          # Opt-in: needs the optional `typle` dependency
          {OeditusCredo.Check.Warning.UnsafeMapAccess, []},

          # Credo opt-in / controversial checks
          {Credo.Check.Refactor.UtcNowTruncate, []},
          {Credo.Check.Consistency.MultiAliasImportRequireUse, []},
          {Credo.Check.Consistency.UnusedVariableNames, []},
          {Credo.Check.Design.DuplicatedCode, []},
          {Credo.Check.Design.SkipTestWithoutComment, []},
          {Credo.Check.Readability.AliasAs, []},
          {Credo.Check.Readability.BlockPipe, []},
          {Credo.Check.Readability.ImplTrue, []},
          {Credo.Check.Readability.MultiAlias, []},
          {Credo.Check.Readability.NestedFunctionCalls, []},
          {Credo.Check.Readability.OneArityFunctionInPipe, []},
          {Credo.Check.Readability.OnePipePerLine, []},
          {Credo.Check.Readability.SeparateAliasRequire, []},
          {Credo.Check.Readability.SingleFunctionToBlockPipe, []},
          {Credo.Check.Readability.SinglePipe, []},
          {Credo.Check.Readability.Specs, []},
          {Credo.Check.Readability.StrictModuleLayout, []},
          {Credo.Check.Readability.WithCustomTaggedTuple, []},
          {Credo.Check.Refactor.ABCSize, []},
          {Credo.Check.Refactor.AppendSingleItem, []},
          {Credo.Check.Refactor.DoubleBooleanNegation, []},
          {Credo.Check.Refactor.FilterReject, []},
          {Credo.Check.Refactor.IoPuts, []},
          {Credo.Check.Refactor.MapMap, []},
          {Credo.Check.Refactor.ModuleDependencies, []},
          {Credo.Check.Refactor.NegatedIsNil, []},
          {Credo.Check.Refactor.PassAsyncInTestCases, []},
          {Credo.Check.Refactor.PipeChainStart, []},
          {Credo.Check.Refactor.RejectFilter, []},
          {Credo.Check.Refactor.VariableRebinding, []},
          {Credo.Check.Warning.LazyLogging, []},
          {Credo.Check.Warning.LeakyEnvironment, []},
          {Credo.Check.Warning.MapGetUnsafePass, []},
          {Credo.Check.Warning.MixEnv, []},
          {Credo.Check.Warning.UnsafeToAtom, []}
        ]
      }
    }
  ]
}
