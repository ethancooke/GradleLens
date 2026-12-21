package lab;

import org.junit.runner.Description;
import org.junit.runner.RunWith;
import org.junit.runner.Runner;
import org.junit.runner.notification.Failure;
import org.junit.runner.notification.RunNotifier;

@RunWith(IndependentTest.Independent.class)
public class IndependentTest {
    public static class Independent extends Runner {
        private final Description root = Description.createSuiteDescription(IndependentTest.class);

        public Independent(Class<?> type) {
            for (String id : new String[]{"shop", "orders"}) {
                root.addChild(Description.createTestDescription("lab.Shared", "checksItems", id));
            }
        }

        @Override public Description getDescription() { return root; }

        @Override public void run(RunNotifier notifier) {
            for (Description child : root.getChildren()) {
                notifier.fireTestStarted(child);
                if (child.equals(root.getChildren().get(0))) {
                    notifier.fireTestFailure(new Failure(child, new AssertionError("first independent test failed")));
                }
                notifier.fireTestFinished(child);
            }
        }
    }
}
