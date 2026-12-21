package lab;

import java.util.List;
import org.junit.runner.Description;
import org.junit.runner.RunWith;
import org.junit.runner.notification.Failure;
import org.junit.runner.notification.RunNotifier;
import org.junit.runners.ParentRunner;
import org.junit.runners.model.InitializationError;

@RunWith(DistinctSuitesTest.ShopAndOrdersRunner.class)
public class DistinctSuitesTest {
    public static final class SharedOrderCase {}

    public static final class ShopAndOrdersRunner extends ParentRunner<String> {
        public ShopAndOrdersRunner(Class<?> testClass) throws InitializationError {
            super(testClass);
        }

        @Override
        protected List<String> getChildren() {
            return List.of("shop", "orders");
        }

        @Override
        protected Description describeChild(String suiteName) {
            Description suite = Description.createSuiteDescription(suiteName);
            suite.addChild(Description.createTestDescription(SharedOrderCase.class, "verifiesCheckout"));
            return suite;
        }

        @Override
        protected void runChild(String suiteName, RunNotifier notifier) {
            Description suite = describeChild(suiteName);
            Description test = suite.getChildren().get(0);
            notifier.fireTestSuiteStarted(suite);
            notifier.fireTestStarted(test);
            if ("shop".equals(suiteName)) {
                notifier.fireTestFailure(new Failure(test, new AssertionError("PRIVATE_ASSERTION_SENTINEL")));
            }
            notifier.fireTestFinished(test);
            notifier.fireTestSuiteFinished(suite);
        }
    }
}
